--
-- PostgreSQL database dump
--

\restrict lCrQ295EG9PaiJK5mXSgBRvJGZYYn1cB1apRa8tJ8F9gIlV3zLRXq6139qT0i9Q

-- Dumped from database version 18.6
-- Dumped by pg_dump version 18.6

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: pgcrypto; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;


--
-- Name: EXTENSION pgcrypto; Type: COMMENT; Schema: -; Owner: 
--

COMMENT ON EXTENSION pgcrypto IS 'cryptographic functions';


--
-- Name: check_order_item_store(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.check_order_item_store() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare v_order_store integer;v_product_store integer;
begin
    if not(pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_manager','member')
        or pg_has_role(session_user,'flower_seller','member')) then raise exception 'Нет права изменять состав заказа';end if;
    select o.store_id,sp.store_id into v_order_store,v_product_store
    from public.orders o join public.store_products sp on sp.store_product_id=new.store_product_id
    where o.order_id=new.order_id for share of o,sp;
    if not found then raise exception 'Заказ или позиция ассортимента не найдены';end if;
    perform public.fs_assert_store(v_order_store);
    if v_order_store<>v_product_store then raise exception 'Товар и заказ относятся к разным магазинам';end if;
    return new;
end
$$;


ALTER FUNCTION public.check_order_item_store() OWNER TO postgres;

--
-- Name: fs_assembly_action(integer, boolean); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_assembly_action(p_assignment integer, p_complete boolean) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare v_task public.order_assignments;v_order public.orders;v_line record;v_batch record;v_need numeric;v_take numeric;
begin
    if not(pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_florist','member')) then
        raise exception 'Операция доступна назначенному флористу';end if;
    perform pg_advisory_xact_lock(73466201);
    select * into v_task from public.order_assignments where assignment_id=p_assignment for update;
    if not found then raise exception 'Задание не найдено';end if;
    if not pg_has_role(session_user,'flower_admin','member') and v_task.employee_id is distinct from public.fs_current_employee() then
        raise exception 'Задание назначено другому флористу';end if;
    select * into v_order from public.orders where order_id=v_task.order_id for update;
    perform public.fs_assert_store(v_order.store_id);
    if not p_complete then
        if v_task.status<>'assigned' or v_order.status not in('new','assembling') then raise exception 'Задание нельзя начать';end if;
        update public.order_assignments set status='in_progress',started_at=now() where assignment_id=p_assignment;
        update public.orders set status='assembling' where order_id=v_task.order_id;
        return;
    end if;
    if v_task.status<>'in_progress' or v_task.started_at is null or v_order.status<>'assembling' then
        raise exception 'Сначала начните сборку';end if;
    if exists(select 1 from public.material_writeoffs where assignment_id=p_assignment and reason='assembly') then
        raise exception 'Материалы задания уже списаны';end if;
    for v_line in select i.order_item_id,pm.material_id,pm.quantity_required*i.quantity as required
        from public.order_items i join public.store_products sp using(store_product_id)
        join public.product_materials pm using(product_id) where i.order_id=v_task.order_id order by i.order_item_id,pm.material_id
    loop
        v_need=v_line.required;
        for v_batch in select b.batch_id,b.quantity-coalesce(w.used,0) as remaining from public.inventory_batches b
            left join(select batch_id,sum(quantity) as used from public.material_writeoffs group by batch_id) w using(batch_id)
            where b.store_id=v_order.store_id and b.material_id=v_line.material_id
                and (b.expiration_date is null or b.expiration_date>=current_date)
                and b.quantity-coalesce(w.used,0)>0 order by b.expiration_date nulls last,b.received_date,b.batch_id for update of b
        loop
            v_take=least(v_need,v_batch.remaining);
            insert into public.material_writeoffs(batch_id,order_item_id,assignment_id,quantity,reason,writeoff_at,notes)
                values(v_batch.batch_id,v_line.order_item_id,p_assignment,v_take,'assembly',now(),'Сборка заказа');
            v_need=v_need-v_take;if v_need<=0 then exit;end if;
        end loop;
        if v_need>0 then raise exception 'Недостаточно свежих материалов для завершения сборки';end if;
    end loop;
    if not found then raise exception 'У заказа нет состава материалов';end if;
    update public.order_assignments set status='completed',completed_at=now() where assignment_id=p_assignment;
    if not exists(select 1 from public.order_assignments where order_id=v_task.order_id and status not in('completed','cancelled')) then
        update public.orders set status='ready' where order_id=v_task.order_id;end if;
end
$$;


ALTER FUNCTION public.fs_assembly_action(p_assignment integer, p_complete boolean) OWNER TO postgres;

--
-- Name: fs_assert_store(integer, boolean); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_assert_store(p_store integer, p_write boolean DEFAULT true) RETURNS void
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
begin
    if not exists(select 1 from public.stores where store_id=p_store) then raise exception 'Магазин не найден'; end if;
    if pg_has_role(session_user,'flower_admin','member') then return; end if;
    if p_write and pg_has_role(session_user,'flower_analyst','member') then raise exception 'Аналитику запрещено изменять данные'; end if;
    if not public.user_has_store_access(p_store) then raise exception 'Нет доступа к этому магазину'; end if;
end
$$;


ALTER FUNCTION public.fs_assert_store(p_store integer, p_write boolean) OWNER TO postgres;

--
-- Name: fs_assign_delivery(integer, timestamp with time zone); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_assign_delivery(p_id integer, p_at timestamp with time zone) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare v_order public.orders;v_courier integer;
begin
    if not(pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_manager','member')) then
        raise exception 'Нет права назначать доставку';end if;
    perform pg_advisory_xact_lock(73466201);
    select * into v_order from public.orders where order_id=p_id for update;
    if not found or v_order.order_type<>'delivery' or v_order.status not in('new','assembling','ready') or p_at<now() then
        raise exception 'Проверьте заказ и время доставки';end if;
    perform public.fs_assert_store(v_order.store_id);
    if exists(select 1 from public.delivery_assignments where order_id=p_id and status<>'cancelled') then
        raise exception 'У заказа уже есть назначение доставки';end if;
    if exists(select 1 from public.order_assignments where order_id=p_id and status not in('completed','cancelled') and coalesce(planned_end,'infinity')>p_at) then
        raise exception 'Сборка не успеет завершиться к доставке';end if;
    select sh.employee_id into v_courier from public.employee_shifts sh join public.employees e using(employee_id)
    join public.job_positions jp using(position_id) join public.employees_stores es on es.employee_id=sh.employee_id and es.store_id=sh.store_id
    where sh.store_id=v_order.store_id and sh.status='scheduled' and lower(jp.position_name)='курьер'
        and sh.shift_start<=p_at and sh.shift_end>=p_at+interval '30 minutes'
        and not exists(select 1 from public.delivery_assignments d where d.courier_employee_id=sh.employee_id and d.status not in('completed','cancelled')
            and coalesce(d.scheduled_delivery_at,d.created_at)<p_at+interval '30 minutes'
            and case when d.started_at is not null and d.completed_at is null then 'infinity'::timestamptz
                else coalesce(d.completed_at,d.scheduled_delivery_at+interval '30 minutes','infinity'::timestamptz) end>p_at)
    order by sh.employee_id limit 1;
    if not found then raise exception 'На выбранное время нет свободного курьера';end if;
    insert into public.delivery_assignments(order_id,courier_employee_id,scheduled_delivery_at,created_at,status)
        values(p_id,v_courier,p_at,now(),'assigned');
end
$$;


ALTER FUNCTION public.fs_assign_delivery(p_id integer, p_at timestamp with time zone) OWNER TO postgres;

--
-- Name: fs_assign_order(integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_assign_order(p_id integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
begin
    if not (pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_manager','member')) then
        raise exception 'Нет права назначать сборку';
    end if;
    perform public.fs_schedule_order(p_id,null::timestamptz);
end
$$;


ALTER FUNCTION public.fs_assign_order(p_id integer) OWNER TO postgres;

--
-- Name: fs_basket_ok(integer, jsonb, timestamp with time zone, integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_basket_ok(p_store integer, p_items jsonb, p_at timestamp with time zone, p_exclude integer) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
    with lines as(select * from jsonb_to_recordset(p_items) as x(store_product_id integer,quantity integer)),
    required as(
        select pm.material_id,sum(pm.quantity_required*x.quantity) as quantity
        from lines x join public.store_products sp using(store_product_id)
        join public.product_materials pm using(product_id) group by pm.material_id),
    stock as(
        select b.material_id,sum(b.quantity-coalesce(w.used,0)) as quantity from public.inventory_batches b
        left join(select batch_id,sum(quantity) as used from public.material_writeoffs group by batch_id) w using(batch_id)
        where b.store_id=p_store and (b.expiration_date is null or b.expiration_date>=p_at::date) group by b.material_id),
    reserved as(
        select pm.material_id,sum(pm.quantity_required*i.quantity) as quantity
        from public.orders o join public.order_items i using(order_id)
        join public.store_products sp using(store_product_id) join public.product_materials pm using(product_id)
        where o.store_id=p_store and o.status in('new','assembling') and o.order_id<>p_exclude group by pm.material_id)
    select jsonb_array_length(p_items)>0 and
        not exists(select 1 from lines x where x.quantity is null or x.quantity<1 or x.quantity>1000 or
            not exists(select 1 from public.store_products sp where sp.store_product_id=x.store_product_id and sp.store_id=p_store)
            or not exists(select 1 from public.store_products sp join public.product_materials pm using(product_id)
                where sp.store_product_id=x.store_product_id)) and
        not exists(select 1 from lines group by store_product_id having count(*)>1) and
        exists(select 1 from required) and not exists(select 1 from required r left join stock s using(material_id)
            left join reserved v using(material_id) where r.quantity>coalesce(s.quantity,0)-coalesce(v.quantity,0))
$$;


ALTER FUNCTION public.fs_basket_ok(p_store integer, p_items jsonb, p_at timestamp with time zone, p_exclude integer) OWNER TO postgres;

--
-- Name: fs_current_employee(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_current_employee() RETURNS integer
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
    select u.employee_id from public.app_users u
    where 'u_' || replace(u.username,'.','_') = session_user and u.is_active
    order by u.user_id limit 1
$$;


ALTER FUNCTION public.fs_current_employee() OWNER TO postgres;

--
-- Name: fs_customer_has_orders(integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_customer_has_orders(p_customer integer) RETURNS TABLE(found boolean)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$ select true from public.orders where customer_id=p_customer limit 1 $$;


ALTER FUNCTION public.fs_customer_has_orders(p_customer integer) OWNER TO postgres;

--
-- Name: fs_delete_order(integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_delete_order(p_id integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare
    v_order public.orders;
begin
    if not (pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_manager','member')) then
        raise exception 'Нет права удалять заказ';
    end if;

    perform pg_advisory_xact_lock(73466201);
    select * into v_order from public.orders where order_id=p_id
        and (pg_has_role(session_user,'flower_admin','member') or public.user_has_store_access(store_id)) for update;
    if not found then raise exception 'Заказ недоступен'; end if;
    perform public.fs_assert_store(v_order.store_id);
    if v_order.status<>'new' then raise exception 'Удалить можно только новый заказ'; end if;

    perform 1 from public.order_assignments where order_id=p_id for update nowait;
    perform 1 from public.delivery_assignments where order_id=p_id for update nowait;
    perform 1 from public.order_items where order_id=p_id for update nowait;

    if exists(select 1 from public.order_assignments where order_id=p_id and
        (started_at is not null or completed_at is not null or status not in ('assigned','pending','cancelled','canceled')))
        or exists(select 1 from public.delivery_assignments where order_id=p_id and
        (started_at is not null or completed_at is not null or status not in ('assigned','pending','cancelled','canceled')))
        or exists(select 1 from public.customer_feedback where order_id=p_id)
        or exists(select 1 from public.material_writeoffs w
            where exists(select 1 from public.order_items i where i.order_id=p_id and i.order_item_id=w.order_item_id)
                or exists(select 1 from public.order_assignments a where a.order_id=p_id and a.assignment_id=w.assignment_id)) then
        raise exception 'У заказа есть история выполнения, списания или отзывы. Удаление запрещено';
    end if;

    delete from public.delivery_assignments where order_id=p_id;
    delete from public.order_assignments where order_id=p_id;
    delete from public.order_items where order_id=p_id;
    delete from public.orders where order_id=p_id;
exception when lock_not_available then
    raise exception 'Заказ сейчас изменяется другим сотрудником. Повторите попытку';
end
$$;


ALTER FUNCTION public.fs_delete_order(p_id integer) OWNER TO postgres;

--
-- Name: fs_delivery_action(integer, boolean); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_delivery_action(p_delivery integer, p_complete boolean) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare v_delivery public.delivery_assignments;v_order public.orders;
begin
    if not(pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_courier','member')) then
        raise exception 'Операция доступна назначенному курьеру';end if;
    select * into v_delivery from public.delivery_assignments where delivery_id=p_delivery for update;
    if not found then raise exception 'Доставка не найдена';end if;
    if not pg_has_role(session_user,'flower_admin','member') and v_delivery.courier_employee_id is distinct from public.fs_current_employee() then
        raise exception 'Доставка назначена другому курьеру';end if;
    select * into v_order from public.orders where order_id=v_delivery.order_id for update;
    perform public.fs_assert_store(v_order.store_id);
    if not p_complete then
        if v_delivery.status not in('assigned','pending') or v_order.status<>'ready' then
            raise exception 'Доставку можно начать после завершения сборки';end if;
        update public.delivery_assignments set status='in_progress',started_at=now() where delivery_id=p_delivery;
        update public.orders set status='delivering' where order_id=v_delivery.order_id;
    else
        if v_delivery.status<>'in_progress' or v_order.status<>'delivering' then raise exception 'Сначала начните доставку';end if;
        update public.delivery_assignments set status='completed',completed_at=now() where delivery_id=p_delivery;
        update public.orders set status='delivered' where order_id=v_delivery.order_id;
    end if;
end
$$;


ALTER FUNCTION public.fs_delivery_action(p_delivery integer, p_complete boolean) OWNER TO postgres;

--
-- Name: fs_employee_city_guard(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_employee_city_guard() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
begin
    if tg_table_name='employees_stores' then
        perform 1 from public.employees where employee_id=new.employee_id for update;
        if exists(select 1 from public.employees_stores es join public.stores s using(store_id)
            join public.stores target on target.store_id=new.store_id
            where es.employee_id=new.employee_id and s.city_id<>target.city_id
                and (tg_op='INSERT' or (es.employee_id,es.store_id)<>(old.employee_id,old.store_id))) then
            raise exception 'Сотрудник может работать в нескольких магазинах только одного города';
        end if;
    elsif new.city_id is distinct from old.city_id then
        perform 1 from public.employees e where exists(select 1 from public.employees_stores es
            where es.store_id=new.store_id and es.employee_id=e.employee_id) order by e.employee_id for update;
        if exists(select 1 from public.employees_stores es join public.employees_stores other using(employee_id)
            join public.stores s on s.store_id=other.store_id
            where es.store_id=new.store_id and other.store_id<>new.store_id and s.city_id<>new.city_id) then
            raise exception 'Изменение города нарушит правило мест работы сотрудника';
        end if;
    end if;
    return new;
end
$$;


ALTER FUNCTION public.fs_employee_city_guard() OWNER TO postgres;

--
-- Name: fs_employee_names(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_employee_names() RETURNS TABLE(employee_id integer, full_name text, position_name text)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
    select e.employee_id,concat_ws(' ',e.last_name,e.first_name,e.middle_name),jp.position_name::text
    from public.employees e join public.job_positions jp using(position_id)
    where pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_analyst','member')
        or e.employee_id=public.fs_current_employee()
        or (not pg_has_role(session_user,'flower_courier','member') and exists(
            select 1 from public.employees_stores es where es.employee_id=e.employee_id and public.user_has_store_access(es.store_id)))
$$;


ALTER FUNCTION public.fs_employee_names() OWNER TO postgres;

--
-- Name: fs_find_order_slot(integer, jsonb, timestamp with time zone, boolean, integer, timestamp with time zone, timestamp with time zone); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_find_order_slot(p_store integer, p_items jsonb, p_requested timestamp with time zone, p_delivery boolean, p_exclude integer, p_start timestamp with time zone, p_delivery_at timestamp with time zone) RETURNS TABLE(start_at timestamp with time zone, end_at timestamp with time zone, florist_id integer, courier_id integer, delivery_at timestamp with time zone, reason text)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare
    v_duration interval;
    v_first timestamptz := greatest(statement_timestamp(),p_requested-interval '7 days');
    v_last timestamptz := greatest(statement_timestamp(),p_requested)+interval '7 days';
    v_slot record;
    v_stock_date date;
    v_stock_ok boolean;
    v_has_stock boolean := false;
    v_has_shift boolean := false;
begin
    select make_interval(mins=>sum(p.assembly_time_minutes*x.quantity)::integer) into v_duration
    from jsonb_to_recordset(p_items) as x(store_product_id integer,quantity integer)
    join public.store_products sp using(store_product_id) join public.products p using(product_id);

    if v_duration is null or v_duration<=interval '0' then
        reason='У заказа нет состава с положительным временем сборки'; return next; return;
    end if;

    for v_slot in
        with shifts as (
            select sh.employee_id,
                greatest(sh.shift_start,case when p_start is null then v_first else v_first-interval '1 minute' end) as first_at,
                least(sh.shift_end-v_duration,v_last-v_duration) as last_at
            from public.employee_shifts sh join public.employees e using(employee_id)
            join public.job_positions jp using(position_id)
            join public.employees_stores es on es.employee_id=sh.employee_id and es.store_id=sh.store_id
            where sh.store_id=p_store and sh.status='scheduled' and lower(jp.position_name collate pg_catalog."unicode")='флорист'
                and sh.shift_end>=v_first
        ), busy as (
            select a.employee_id,least(a.started_at,coalesce(a.planned_start,a.assigned_at)) as first_at,
                case when a.started_at is not null and a.completed_at is null then 'infinity'::timestamptz
                    else coalesce(a.planned_end,'infinity'::timestamptz) end as last_at
            from public.order_assignments a
            where a.order_id<>p_exclude and a.status not in ('completed','cancelled','canceled')
                and exists(select 1 from shifts sh where sh.employee_id=a.employee_id)
        )
        select sh.employee_id, candidate.at, candidate.at+v_duration as finish_at
        from shifts sh cross join lateral (
            select p_start as at where p_start is not null
            union
            select slot.at from generate_series(sh.first_at,sh.last_at,interval '15 minutes') slot(at) where p_start is null
            union
            select least(sh.last_at,coalesce(p_requested-v_duration,sh.last_at)) where p_start is null
            union
            select b.last_at from busy b where p_start is null and b.employee_id=sh.employee_id
            union
            select b.first_at-v_duration from busy b where p_start is null and b.employee_id=sh.employee_id
        ) candidate
        where candidate.at between sh.first_at and sh.last_at
            and not exists(select 1 from busy b where b.employee_id=sh.employee_id
                and b.first_at<candidate.at+v_duration and b.last_at>candidate.at)
        order by case when candidate.at+v_duration<=p_requested then 0 else 1 end,
            case when candidate.at+v_duration<=p_requested then candidate.at end desc,
            candidate.at,sh.employee_id
    loop
        v_has_shift=true;
        if v_stock_date is distinct from v_slot.finish_at::date then
            v_stock_date=v_slot.finish_at::date;
            v_stock_ok=public.fs_basket_ok(p_store,p_items,v_slot.finish_at,p_exclude);
        end if;
        if not v_stock_ok then continue; end if;
        v_has_stock=true;

        if p_delivery then
            with shifts as (
                select sh.employee_id,greatest(sh.shift_start,v_slot.finish_at,p_requested) as first_at,
                    least(sh.shift_end-interval '30 minutes',v_last) as last_at
                from public.employee_shifts sh join public.employees e using(employee_id)
                join public.job_positions jp using(position_id)
                join public.employees_stores es on es.employee_id=sh.employee_id and es.store_id=sh.store_id
                where sh.store_id=p_store and sh.status='scheduled' and lower(jp.position_name collate pg_catalog."unicode")='курьер'
            ), busy as (
                select d.courier_employee_id,
                    least(d.started_at,coalesce(d.scheduled_delivery_at,d.created_at)) as first_at,
                    case when d.started_at is not null and d.completed_at is null then 'infinity'::timestamptz
                        else coalesce(d.scheduled_delivery_at+interval '30 minutes','infinity'::timestamptz) end as last_at
                from public.delivery_assignments d
                where d.order_id<>p_exclude and d.status not in ('completed','cancelled','canceled')
                    and exists(select 1 from shifts sh where sh.employee_id=d.courier_employee_id)
            )
            select sh.employee_id,candidate.at into courier_id,delivery_at
            from shifts sh cross join lateral (
                select coalesce(p_delivery_at,sh.first_at) as at
                union
                select b.last_at from busy b where p_delivery_at is null and b.courier_employee_id=sh.employee_id
            ) candidate
            where candidate.at between sh.first_at and sh.last_at
                and not exists(select 1 from busy b where b.courier_employee_id=sh.employee_id
                    and b.first_at<candidate.at+interval '30 minutes' and b.last_at>candidate.at)
            order by candidate.at,sh.employee_id limit 1;
            if not found then exit; end if;
        end if;

        start_at=v_slot.at;
        end_at=v_slot.finish_at;
        florist_id=v_slot.employee_id;
        reason='Доступен весь состав заказа';
        return next; return;
    end loop;

    reason=case when not v_has_shift then 'Нет свободного флориста в пределах поиска'
        when not v_has_stock then 'Недостаточно свежих материалов на весь состав с учётом резервов'
        else 'Нет свободного курьера в пределах поиска' end;
    return next;
end
$$;


ALTER FUNCTION public.fs_find_order_slot(p_store integer, p_items jsonb, p_requested timestamp with time zone, p_delivery boolean, p_exclude integer, p_start timestamp with time zone, p_delivery_at timestamp with time zone) OWNER TO postgres;

--
-- Name: fs_inventory_guard(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_inventory_guard() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
begin
    if new.quantity<=0 or new.unit_cost<0 or new.received_date>current_date
        or new.expiration_date<new.received_date then raise exception 'Проверьте количество, закупочную цену и даты партии';end if;
    if tg_op='UPDATE' and (new.quantity,new.store_id,new.material_id) is distinct from(old.quantity,old.store_id,old.material_id)
        and exists(select 1 from public.material_writeoffs where batch_id=old.batch_id) then
        raise exception 'Партия имеет историю списаний. Исходное количество и принадлежность изменять нельзя';end if;
    return new;
end
$$;


ALTER FUNCTION public.fs_inventory_guard() OWNER TO postgres;

--
-- Name: fs_item_guard(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_item_guard() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare v_order integer;v_status text;
begin
    v_order=case when tg_op='DELETE' then old.order_id else new.order_id end;
    select status into v_status from public.orders where order_id=v_order for update;
    if v_status is distinct from 'new' then raise exception 'Состав изменяется только у нового заказа';end if;
    if pg_has_role(session_user,'flower_seller','member') and not pg_has_role(session_user,'flower_admin','member')
        and not pg_has_role(session_user,'flower_manager','member') and
        (select pg_xact_status(xmin::text::xid8) from public.orders where order_id=v_order) is distinct from 'in progress' then
        raise exception 'Продавец может добавлять позиции только при создании нового заказа';end if;
    if tg_op<>'DELETE' and (new.quantity<1 or new.quantity>1000 or new.unit_price<=0) then raise exception 'Проверьте количество и цену';end if;
    if tg_op<>'INSERT' and exists(select 1 from public.material_writeoffs where order_item_id=old.order_item_id) then
        raise exception 'Позиция имеет историю списаний';end if;
    if tg_op='UPDATE' and new.order_id<>old.order_id then raise exception 'Нельзя переносить позицию в другой заказ';end if;
    if tg_op='DELETE' then return old;end if;
    return new;
end
$$;


ALTER FUNCTION public.fs_item_guard() OWNER TO postgres;

--
-- Name: fs_order_guard(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_order_guard() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
begin
    if tg_op='UPDATE' and not(pg_has_role(session_user,'flower_admin','member')
        or pg_has_role(session_user,'flower_manager','member')
        or pg_has_role(session_user,'flower_florist','member')
        or pg_has_role(session_user,'flower_courier','member')) then
        raise exception 'Нет права изменять существующий заказ';end if;
    if new.order_type not in('pickup','delivery') or new.status not in('new','assembling','ready','delivering','delivered','cancelled') then
        raise exception 'Недопустимый тип или статус заказа';end if;
    if new.order_type='delivery' and (length(btrim(coalesce(new.delivery_address,'')))<8
        or new.delivery_address !~ '[0-9]' or new.delivery_address !~ '[[:alpha:]]') then raise exception 'Укажите полный адрес доставки';end if;
    if tg_op='INSERT' and new.status<>'new' then raise exception 'Новый заказ должен иметь начальный статус';end if;
    if tg_op='UPDATE' and old.status<>new.status then
        if not(old.status='new' and new.status in('assembling','cancelled') or
            old.status='assembling' and new.status in('ready','cancelled') or
            old.status='ready' and new.status in('delivering','delivered','cancelled') or
            old.status='delivering' and new.status='delivered') then raise exception 'Недопустимый переход статуса заказа';end if;
        if new.status='ready' and (not exists(select 1 from public.order_assignments where order_id=new.order_id and status='completed')
            or exists(select 1 from public.order_assignments where order_id=new.order_id and status not in('completed','cancelled'))) then
            raise exception 'Сначала завершите все задания на сборку';end if;
        if new.status='delivered' and new.order_type='delivery' and not exists(
            select 1 from public.delivery_assignments where order_id=new.order_id and status='completed') then
            raise exception 'Сначала завершите доставку';end if;
    end if;
    if tg_op='UPDATE' and old.status<>'new' and (new.customer_id,new.store_id,new.order_type,new.requested_time,new.delivery_address,new.special_requests)
        is distinct from(old.customer_id,old.store_id,old.order_type,old.requested_time,old.delivery_address,old.special_requests) then
        raise exception 'Состав и реквизиты принятого в работу заказа изменять нельзя';end if;
    return new;
end
$$;


ALTER FUNCTION public.fs_order_guard() OWNER TO postgres;

--
-- Name: fs_order_not_empty(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_order_not_empty() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare
    v_id integer;
    v_order public.orders;
    v_items jsonb;
    v_assembly_end timestamptz;
begin
    if tg_table_name='order_items' and tg_op='DELETE' then v_id=old.order_id; else v_id=new.order_id; end if;
    select * into v_order from public.orders where order_id=v_id;
    if not found or v_order.status='cancelled' then return null; end if;

    select jsonb_agg(jsonb_build_object('store_product_id',store_product_id,'quantity',quantity)) into v_items
    from public.order_items where order_id=v_id;
    if v_items is null then raise exception 'Нельзя сохранить пустой заказ'; end if;
    if v_order.status in ('new','assembling') then
        perform pg_advisory_xact_lock(73466201);
        select max(planned_end) into v_assembly_end from public.order_assignments
        where order_id=v_id and status not in ('cancelled','canceled');
        if not public.fs_basket_ok(v_order.store_id,v_items,greatest(coalesce(v_assembly_end,v_order.requested_time),now()),v_id) then
            raise exception 'Недостаточно свежих материалов для всего заказа с учётом резервов';
        end if;
    end if;
    return null;
end
$$;


ALTER FUNCTION public.fs_order_not_empty() OWNER TO postgres;

--
-- Name: fs_order_options(integer, jsonb, timestamp with time zone, boolean, integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_order_options(p_store integer, p_items jsonb, p_requested timestamp with time zone, p_delivery boolean, p_exclude integer DEFAULT 0) RETURNS TABLE(store_id integer, store_name text, start_at timestamp with time zone, end_at timestamp with time zone, florist_id integer, courier_id integer, delivery_at timestamp with time zone, available boolean, reason text, items jsonb)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare
    v_candidate record;
    v_slot record;
    v_city integer;
begin
    perform public.fs_assert_store(p_store,false);
    if p_items is null or jsonb_typeof(p_items)<>'array' then raise exception 'Добавьте позиции заказа'; end if;
    if jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Добавьте от 1 до 100 позиций заказа'; end if;
    if exists(select 1 from jsonb_to_recordset(p_items) as x(store_product_id integer,quantity integer)
        left join public.store_products sp using(store_product_id)
        where sp.store_id is distinct from p_store or x.quantity is null or x.quantity not between 1 and 1000) then
        raise exception 'Состав заказа содержит недопустимое количество или товар другого магазина';
    end if;
    if p_exclude<>0 and not exists(select 1 from public.orders o where o.order_id=p_exclude and o.store_id=p_store) then
        raise exception 'Редактируемый заказ недоступен';
    end if;

    select s.city_id into v_city from public.stores s where s.store_id=p_store;
    for v_candidate in
        select s.store_id,concat_ws(', ',c.city_name,s.address) as address
        from public.stores s join public.cities c using(city_id)
        where s.city_id=v_city
        order by (s.store_id=p_store) desc,s.store_id
    loop
        store_id=v_candidate.store_id;
        store_name=v_candidate.address;
        select jsonb_agg(jsonb_build_object('store_product_id',target.store_product_id,'quantity',x.quantity)) into items
        from jsonb_to_recordset(p_items) as x(store_product_id integer,quantity integer)
        join public.store_products source on source.store_product_id=x.store_product_id
        left join public.store_products target on target.product_id=source.product_id and target.store_id=v_candidate.store_id;
        if exists(select 1 from jsonb_array_elements(items) x where x->>'store_product_id' is null) then continue; end if;

        select * into v_slot from public.fs_find_order_slot(store_id,items,p_requested,p_delivery,p_exclude,null,null);
        start_at=v_slot.start_at;
        end_at=v_slot.end_at;
        florist_id=v_slot.florist_id;
        courier_id=v_slot.courier_id;
        delivery_at=v_slot.delivery_at;
        available=start_at is not null;
        reason=v_slot.reason;
        if store_id<>p_store then
            if not available then continue; end if;
            if not (pg_has_role(session_user,'flower_admin','member') or public.user_has_store_access(store_id)) then
                florist_id=null; courier_id=null; items=null;
            end if;
        end if;
        return next;
    end loop;
end
$$;


ALTER FUNCTION public.fs_order_options(p_store integer, p_items jsonb, p_requested timestamp with time zone, p_delivery boolean, p_exclude integer) OWNER TO postgres;

--
-- Name: fs_order_status(integer, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_order_status(p_id integer, p_status text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare v_order public.orders;
begin
    if not(pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_manager','member')) then
        raise exception 'Нет права изменять статус заказа';end if;
    select * into v_order from public.orders where order_id=p_id for update;
    if not found then raise exception 'Заказ не найден';end if;
    perform public.fs_assert_store(v_order.store_id);
    if p_status='delivered' and v_order.order_type<>'pickup' then raise exception 'Доставку завершает назначенный курьер';end if;
    if p_status='cancelled' then
        if exists(select 1 from public.delivery_assignments where order_id=p_id and started_at is not null) then
            raise exception 'Нельзя отменить заказ после начала доставки';end if;
        update public.order_assignments set status='cancelled' where order_id=p_id and status not in('completed','cancelled');
        update public.delivery_assignments set status='cancelled' where order_id=p_id and status not in('completed','cancelled');
    end if;
    update public.orders set status=p_status where order_id=p_id;
end
$$;


ALTER FUNCTION public.fs_order_status(p_id integer, p_status text) OWNER TO postgres;

--
-- Name: fs_prepare_order_edit(integer, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_prepare_order_edit(p_id integer, p_version text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare v_order public.orders;
begin
    if not(pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_manager','member')) then
        raise exception 'Нет права редактировать заказ';end if;
    select * into v_order from public.orders where order_id=p_id for update;
    if not found then raise exception 'Заказ не найден';end if;
    perform public.fs_assert_store(v_order.store_id);
    if v_order.status<>'new' or (select xmin::text from public.orders where order_id=p_id)<>p_version then
        raise exception 'Заказ изменён другим пользователем или уже передан в работу. Откройте его заново';end if;
    if exists(select 1 from public.order_assignments where order_id=p_id and (started_at is not null or status not in('assigned','cancelled')))
        or exists(select 1 from public.delivery_assignments where order_id=p_id and (started_at is not null or status not in('assigned','pending','cancelled'))) then
        raise exception 'Заказ уже имеет историю выполнения';end if;
end
$$;


ALTER FUNCTION public.fs_prepare_order_edit(p_id integer, p_version text) OWNER TO postgres;

--
-- Name: fs_purchase_guard(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_purchase_guard() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
begin
    perform public.fs_assert_store(new.store_id);
    if new.quantity<=0 or new.status not in('pending','approved','ordered','received','cancelled') then
        raise exception 'Проверьте количество и статус заявки';
    end if;
    if not exists(select 1 from public.employees_stores where employee_id=new.requested_by_employee_id and store_id=new.store_id) then
        raise exception 'Сотрудник не работает в выбранном магазине';
    end if;
    if tg_op='INSERT' and not pg_has_role(session_user,'flower_admin','member') and
        (new.requested_by_employee_id<>public.fs_current_employee() or
            not(pg_has_role(session_user,'flower_manager','member') or pg_has_role(session_user,'flower_florist','member'))) then
        raise exception 'Заявку можно оформлять только от своего имени';
    end if;
    if tg_op='UPDATE' and not pg_has_role(session_user,'flower_admin','member') and
        (new.store_id,new.material_id,new.requested_by_employee_id,new.quantity,new.request_date) is distinct from
        (old.store_id,old.material_id,old.requested_by_employee_id,old.quantity,old.request_date) then
        raise exception 'После создания заявки можно изменять только её статус и примечание';end if;
    if tg_op='INSERT' and new.status<>'pending' then raise exception 'Новая заявка должна ожидать рассмотрения'; end if;
    if tg_op='UPDATE' and new.status<>old.status and not(
        old.status='pending' and new.status in('approved','cancelled') or
        old.status='approved' and new.status in('ordered','cancelled') or
        old.status='ordered' and new.status in('received','cancelled')) then raise exception 'Недопустимый переход статуса заявки'; end if;
    return new;
end
$$;


ALTER FUNCTION public.fs_purchase_guard() OWNER TO postgres;

--
-- Name: fs_purchase_status(integer, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_purchase_status(p_id integer, p_status text) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
begin
    if not(pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_manager','member')) then
        raise exception 'Нет права изменять статус заявки'; end if;
    update public.purchase_requests set status=p_status where request_id=p_id;
    if not found then raise exception 'Заявка недоступна'; end if;
end
$$;


ALTER FUNCTION public.fs_purchase_status(p_id integer, p_status text) OWNER TO postgres;

--
-- Name: fs_register_user(integer, text, text, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_register_user(p_employee integer, p_login text, p_password text, p_role text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    SET password_encryption TO 'scram-sha-256'
    AS $_$
declare v_user integer;v_role integer;
begin
    if not pg_has_role(session_user,'flower_admin','member') then raise exception 'Регистрация доступна только администратору';end if;
    if p_role not in('flower_admin','flower_analyst','flower_manager','flower_florist','flower_seller','flower_courier') then
        raise exception 'Недопустимая роль';end if;
    if p_login is null or p_login !~ '^u_[a-z][a-z0-9_]{2,55}$' then
        raise exception 'Логин должен начинаться с u_, содержать латинские строчные буквы, цифры и подчёркивания';end if;
    if p_password is null or length(p_password)<10 or length(p_password)>128 then raise exception 'Пароль должен содержать от 10 до 128 символов';end if;
    perform pg_advisory_xact_lock(73466202);
    perform 1 from public.employees where employee_id=p_employee for update;
    if not found then raise exception 'Выберите существующего сотрудника';end if;
    if not exists(select 1 from public.employees_stores where employee_id=p_employee) then
        raise exception 'Сначала назначьте сотруднику место работы';end if;
    if exists(select 1 from pg_roles where rolname=p_login) or exists(
        select 1 from public.app_users where 'u_' || replace(username,'.','_')=p_login or employee_id=p_employee) then
        raise exception 'Логин или учётная запись сотрудника уже существует';end if;
    select role_id into v_role from public.app_roles where role_name=substr(p_role,8);
    if v_role is null then raise exception 'Прикладная роль не найдена';end if;
    execute format('create role %I login inherit nosuperuser nocreatedb nocreaterole noreplication nobypassrls password %L',p_login,p_password);
    execute format('grant %I to %I',p_role,p_login);
    insert into public.app_users(employee_id,username,password_hash,is_active,created_at)
        values(p_employee,substr(p_login,3),'postgresql:scram-sha-256',true,now()) returning user_id into v_user;
    insert into public.user_roles(user_id,role_id) values(v_user,v_role);
exception
    when raise_exception then raise;
    when others then raise exception 'Регистрация не выполнена. Проверьте уникальность логина и установку серверной функции';
end
$_$;


ALTER FUNCTION public.fs_register_user(p_employee integer, p_login text, p_password text, p_role text) OWNER TO postgres;

--
-- Name: fs_schedule_order(integer, timestamp with time zone); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_schedule_order(p_id integer, p_start timestamp with time zone) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
    select public.fs_schedule_order(p_id,p_start,null::timestamptz)
$$;


ALTER FUNCTION public.fs_schedule_order(p_id integer, p_start timestamp with time zone) OWNER TO postgres;

--
-- Name: fs_schedule_order(integer, timestamp with time zone, timestamp with time zone); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_schedule_order(p_id integer, p_start timestamp with time zone, p_delivery_at timestamp with time zone) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare
    v_order public.orders;
    v_items jsonb;
    v_slot record;
    v_assignment integer;
begin
    if not (pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_manager','member')
        or pg_has_role(session_user,'flower_seller','member')) then raise exception 'Нет права оформлять заказ'; end if;
    perform pg_advisory_xact_lock(73466201);
    select * into v_order from public.orders where order_id=p_id for update;
    if not found or v_order.status<>'new' then raise exception 'Нужен новый доступный заказ'; end if;
    perform public.fs_assert_store(v_order.store_id);
    if pg_has_role(session_user,'flower_seller','member') and not pg_has_role(session_user,'flower_admin','member')
        and not pg_has_role(session_user,'flower_manager','member') and
        (select pg_xact_status(xmin::text::xid8) from public.orders where order_id=p_id) is distinct from 'in progress' then
        raise exception 'Продавец может назначать сборку только при создании нового заказа';
    end if;
    if exists(select 1 from public.order_assignments where order_id=p_id and started_at is not null) then
        raise exception 'Сборка заказа уже начата';
    end if;

    select jsonb_agg(jsonb_build_object('store_product_id',store_product_id,'quantity',quantity)) into v_items
    from public.order_items where order_id=p_id;
    if v_items is null then raise exception 'Нельзя сохранить пустой заказ'; end if;
    select * into v_slot from public.fs_find_order_slot(v_order.store_id,v_items,v_order.requested_time,
        v_order.order_type='delivery',p_id,p_start,p_delivery_at);
    if v_slot.start_at is null or (v_order.requested_time is not null and
        (case when v_order.order_type='delivery' then v_slot.delivery_at is distinct from v_order.requested_time
            else v_slot.end_at>v_order.requested_time end)) then
        raise exception 'Материалы или согласованное время больше недоступны. Подберите новый вариант';
    end if;

    select assignment_id into v_assignment from public.order_assignments
    where order_id=p_id and status not in ('cancelled','canceled') order by assignment_id limit 1 for update;
    if found then
        update public.order_assignments set employee_id=v_slot.florist_id,planned_start=v_slot.start_at,planned_end=v_slot.end_at
        where assignment_id=v_assignment;
    else
        insert into public.order_assignments(order_id,employee_id,assigned_at,status,planned_start,planned_end)
        values(p_id,v_slot.florist_id,now(),'assigned',v_slot.start_at,v_slot.end_at);
    end if;
    if v_order.order_type='delivery' then
        update public.delivery_assignments set courier_employee_id=v_slot.courier_id,scheduled_delivery_at=v_slot.delivery_at
        where order_id=p_id and status in ('assigned','pending');
        if not found then
            insert into public.delivery_assignments(order_id,courier_employee_id,scheduled_delivery_at,created_at,status)
            values(p_id,v_slot.courier_id,v_slot.delivery_at,now(),'assigned');
        end if;
    else
        update public.delivery_assignments set status='cancelled' where order_id=p_id and status in ('assigned','pending');
    end if;
end
$$;


ALTER FUNCTION public.fs_schedule_order(p_id integer, p_start timestamp with time zone, p_delivery_at timestamp with time zone) OWNER TO postgres;

--
-- Name: fs_set_user_role(integer, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_set_user_role(p_user integer, p_role text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $_$
declare v_login text;v_role integer;v_old text;
begin
    if not pg_has_role(session_user,'flower_admin','member') then raise exception 'Назначение ролей доступно только администратору';end if;
    if p_role not in('flower_admin','flower_analyst','flower_manager','flower_florist','flower_seller','flower_courier') then
        raise exception 'Недопустимая роль';end if;
    select 'u_' || replace(username,'.','_') into v_login from public.app_users where user_id=p_user and is_active for update;
    if not found or v_login=session_user or v_login !~ '^u_[a-z][a-z0-9_]{2,55}$' then
        raise exception 'Нельзя изменить роль этой учётной записи';end if;
    if not exists(select 1 from pg_roles where rolname=v_login and rolcanlogin and not rolsuper and not rolcreaterole and not rolbypassrls) then
        raise exception 'Учётная запись не является обычным пользователем приложения';end if;
    if exists(select 1 from pg_auth_members m join pg_roles r on r.oid=m.roleid join pg_roles u on u.oid=m.member
        where u.rolname=v_login and r.rolname not in('flower_admin','flower_analyst','flower_manager','flower_florist','flower_seller','flower_courier')) then
        raise exception 'Учётная запись имеет внешние роли и требует проверки владельцем БД';end if;
    select role_id into v_role from public.app_roles where role_name=substr(p_role,8);
    if v_role is null then raise exception 'Прикладная роль не найдена';end if;
    for v_old in select r.rolname from pg_auth_members m join pg_roles r on r.oid=m.roleid join pg_roles u on u.oid=m.member
        where u.rolname=v_login and r.rolname in('flower_admin','flower_analyst','flower_manager','flower_florist','flower_seller','flower_courier')
    loop execute format('revoke %I from %I',v_old,v_login);end loop;
    execute format('grant %I to %I',p_role,v_login);
    delete from public.user_roles where user_id=p_user;
    insert into public.user_roles(user_id,role_id) values(p_user,v_role);
end
$_$;


ALTER FUNCTION public.fs_set_user_role(p_user integer, p_role text) OWNER TO postgres;

--
-- Name: fs_shift_guard(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_shift_guard() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
begin
    perform 1 from public.employees where employee_id=new.employee_id for update;
    if new.shift_end<=new.shift_start or not exists(select 1 from public.employees_stores
        where employee_id=new.employee_id and store_id=new.store_id) then raise exception 'Проверьте место работы и время смены';end if;
    if new.status='scheduled' and exists(select 1 from public.employee_shifts sh
        where sh.employee_id=new.employee_id and sh.shift_id<>new.shift_id and sh.status='scheduled'
            and sh.shift_start<new.shift_end and sh.shift_end>new.shift_start) then raise exception 'Смены сотрудника не должны пересекаться';end if;
    return new;
end
$$;


ALTER FUNCTION public.fs_shift_guard() OWNER TO postgres;

--
-- Name: fs_writeoff_waste(integer, numeric, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fs_writeoff_waste(p_batch integer, p_quantity numeric, p_notes text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
declare v_store integer;
begin
    if not(pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_manager','member')
        or pg_has_role(session_user,'flower_florist','member')) then raise exception 'Нет права списывать материалы';end if;
    select store_id into v_store from public.inventory_batches where batch_id=p_batch;
    if not found then raise exception 'Партия недоступна';end if;
    perform public.fs_assert_store(v_store);
    if p_quantity is null or p_quantity<=0 or length(btrim(coalesce(p_notes,'')))=0 then
        raise exception 'Укажите положительное количество и причину списания';end if;
    insert into public.material_writeoffs(batch_id,quantity,reason,writeoff_at,notes)
        values(p_batch,p_quantity,'waste',now(),p_notes);
end
$$;


ALTER FUNCTION public.fs_writeoff_waste(p_batch integer, p_quantity numeric, p_notes text) OWNER TO postgres;

--
-- Name: get_alternative_stores(integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.get_alternative_stores(p_store_product_id integer) RETURNS TABLE(alternative_store_id integer, alternative_store_product_id integer, alternative_price numeric)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
        select f.*
        from public.suggest_alternative_stores(p_store_product_id) f
        where exists (
            select 1
            from public.store_products sp
            where sp.store_product_id = p_store_product_id
                and public.user_has_store_access(sp.store_id)
        );
    $$;


ALTER FUNCTION public.get_alternative_stores(p_store_product_id integer) OWNER TO postgres;

--
-- Name: get_assembly_time(integer, timestamp with time zone); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.get_assembly_time(p_store_product_id integer, p_requested_start timestamp with time zone) RETURNS TABLE(florist_id integer, available_start timestamp with time zone, available_end timestamp with time zone)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
        select f.*
        from public.suggest_assembly_time(
            p_store_product_id,
            p_requested_start
        ) f
        where exists (
            select 1
            from public.store_products sp
            where sp.store_product_id = p_store_product_id
                and public.user_has_store_access(sp.store_id)
        );
    $$;


ALTER FUNCTION public.get_assembly_time(p_store_product_id integer, p_requested_start timestamp with time zone) OWNER TO postgres;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: inventory_batches; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.inventory_batches (
    batch_id integer NOT NULL,
    store_id integer NOT NULL,
    material_id integer NOT NULL,
    supplier_id integer NOT NULL,
    quantity numeric(12,2) NOT NULL,
    received_date date NOT NULL,
    expiration_date date,
    unit_cost numeric(12,2) NOT NULL,
    CONSTRAINT chk_batches_quantity CHECK ((quantity > (0)::numeric))
);


ALTER TABLE public.inventory_batches OWNER TO postgres;

--
-- Name: material_writeoffs; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.material_writeoffs (
    writeoff_id integer NOT NULL,
    batch_id integer NOT NULL,
    order_item_id integer,
    assignment_id integer,
    quantity numeric(12,2) NOT NULL,
    reason character varying(20) NOT NULL,
    writeoff_at timestamp with time zone NOT NULL,
    notes text,
    CONSTRAINT chk_writeoffs_assembly CHECK ((((reason)::text <> 'assembly'::text) OR (order_item_id IS NOT NULL))),
    CONSTRAINT chk_writeoffs_quantity CHECK ((quantity > (0)::numeric)),
    CONSTRAINT chk_writeoffs_reason CHECK (((reason)::text = ANY ((ARRAY['assembly'::character varying, 'waste'::character varying])::text[])))
);


ALTER TABLE public.material_writeoffs OWNER TO postgres;

--
-- Name: product_materials; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.product_materials (
    product_id integer NOT NULL,
    material_id integer NOT NULL,
    quantity_required numeric(12,2) NOT NULL
);


ALTER TABLE public.product_materials OWNER TO postgres;

--
-- Name: products; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.products (
    product_id integer NOT NULL,
    product_name character varying(150) NOT NULL,
    category character varying(100) NOT NULL,
    assembly_time_minutes integer NOT NULL,
    notes text
);


ALTER TABLE public.products OWNER TO postgres;

--
-- Name: store_products; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.store_products (
    store_product_id integer NOT NULL,
    store_id integer NOT NULL,
    product_id integer NOT NULL,
    price numeric(12,2) NOT NULL
);


ALTER TABLE public.store_products OWNER TO postgres;

--
-- Name: store_product_availability; Type: VIEW; Schema: public; Owner: postgres
--

CREATE VIEW public.store_product_availability WITH (security_invoker='true') AS
 WITH available_stock AS (
         SELECT ib.store_id,
            ib.material_id,
            sum((ib.quantity - COALESCE(w.written_off, (0)::numeric))) AS available_quantity
           FROM (public.inventory_batches ib
             LEFT JOIN ( SELECT material_writeoffs.batch_id,
                    sum(material_writeoffs.quantity) AS written_off
                   FROM public.material_writeoffs
                  GROUP BY material_writeoffs.batch_id) w ON ((ib.batch_id = w.batch_id)))
          WHERE ((ib.expiration_date IS NULL) OR (ib.expiration_date >= CURRENT_DATE))
          GROUP BY ib.store_id, ib.material_id
        )
 SELECT sp.store_product_id,
    sp.store_id,
    p.product_name,
    sp.price,
    COALESCE(bool_and((COALESCE(s.available_quantity, (0)::numeric) >= pm.quantity_required)), false) AS is_available
   FROM (((public.store_products sp
     JOIN public.products p ON ((sp.product_id = p.product_id)))
     LEFT JOIN public.product_materials pm ON ((p.product_id = pm.product_id)))
     LEFT JOIN available_stock s ON (((s.store_id = sp.store_id) AND (s.material_id = pm.material_id))))
  GROUP BY sp.store_product_id, sp.store_id, p.product_name, sp.price;


ALTER VIEW public.store_product_availability OWNER TO postgres;

--
-- Name: get_store_product_availability(integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.get_store_product_availability(p_store_id integer) RETURNS SETOF public.store_product_availability
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
        select a.*
        from public.store_product_availability a
        where a.store_id = p_store_id
            and (
                public.user_has_store_access(p_store_id)
                or pg_has_role(session_user, 'flower_admin', 'member')
                or pg_has_role(session_user, 'flower_analyst', 'member')
            );
    $$;


ALTER FUNCTION public.get_store_product_availability(p_store_id integer) OWNER TO postgres;

--
-- Name: prevent_store_change_with_items(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.prevent_store_change_with_items() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF NEW.store_id IS DISTINCT FROM OLD.store_id THEN

        IF TG_TABLE_NAME = 'orders' THEN
            IF EXISTS (
                SELECT 1
                FROM public.order_items
                WHERE order_id = OLD.order_id
            ) THEN
                RAISE EXCEPTION
                    'Нельзя изменить магазин заказа с существующими позициями';
            END IF;

        ELSIF TG_TABLE_NAME = 'store_products' THEN
            IF EXISTS (
                SELECT 1
                FROM public.order_items
                WHERE store_product_id = OLD.store_product_id
            ) THEN
                RAISE EXCEPTION
                    'Нельзя изменить магазин товара, используемого в заказах';
            END IF;
        END IF;

    END IF;

    RETURN NEW;
END;
$$;


ALTER FUNCTION public.prevent_store_change_with_items() OWNER TO postgres;

--
-- Name: suggest_alternative_stores(integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.suggest_alternative_stores(p_store_product_id integer) RETURNS TABLE(alternative_store_id integer, alternative_store_product_id integer, alternative_price numeric)
    LANGUAGE sql STABLE
    AS $$
    select
        sp2.store_id,
        sp2.store_product_id,
        sp2.price
    from public.store_products sp1
    join public.store_products sp2
        on sp1.product_id = sp2.product_id
        and sp1.store_id <> sp2.store_id
    join public.stores s1
        on sp1.store_id = s1.store_id
    join public.stores s2
        on sp2.store_id = s2.store_id
    join public.store_product_availability a
        on sp2.store_product_id = a.store_product_id
    where sp1.store_product_id = p_store_product_id
        and s1.city_id = s2.city_id
        and a.is_available = true
    order by sp2.price, sp2.store_id;
$$;


ALTER FUNCTION public.suggest_alternative_stores(p_store_product_id integer) OWNER TO postgres;

--
-- Name: suggest_assembly_time(integer, timestamp with time zone); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.suggest_assembly_time(p_store_product_id integer, p_requested_start timestamp with time zone) RETURNS TABLE(florist_id integer, available_start timestamp with time zone, available_end timestamp with time zone)
    LANGUAGE sql STABLE
    AS $$
    select
        e.employee_id,
        slot.start_time,
        slot.start_time + make_interval(mins => p.assembly_time_minutes)
    from public.store_products sp
    join public.products p
        on sp.product_id = p.product_id
    join public.employee_shifts sh
        on sh.store_id = sp.store_id
    join public.employees e
        on sh.employee_id = e.employee_id
    join public.job_positions jp
        on e.position_id = jp.position_id
    join public.employees_stores es
        on es.employee_id = e.employee_id
        and es.store_id = sp.store_id
    cross join lateral generate_series(
        greatest(sh.shift_start, p_requested_start),
        sh.shift_end - make_interval(mins => p.assembly_time_minutes),
        interval '15 minutes'
    ) as slot(start_time)
    where sp.store_product_id = p_store_product_id
        and lower(jp.position_name) = 'флорист'
        and sh.status = 'scheduled'
        and not exists (
            select 1
            from public.order_assignments oa
            where oa.employee_id = e.employee_id
                and oa.status not in ('completed', 'cancelled', 'canceled')
                and coalesce(oa.planned_start, oa.started_at, oa.assigned_at)
                    < slot.start_time + make_interval(mins => p.assembly_time_minutes)
                and coalesce(oa.planned_end, 'infinity'::timestamptz)
                    > slot.start_time
        )
    order by slot.start_time, e.employee_id
    limit 1;
$$;


ALTER FUNCTION public.suggest_assembly_time(p_store_product_id integer, p_requested_start timestamp with time zone) OWNER TO postgres;

--
-- Name: user_has_store_access(integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.user_has_store_access(p_store_id integer) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $$
    select exists (
        select 1
        from public.app_users u
        join public.employees_stores es
            on u.employee_id = es.employee_id
        where 'u_' || replace(u.username, '.', '_') = session_user
            and u.is_active = true
            and es.store_id = p_store_id
    );
$$;


ALTER FUNCTION public.user_has_store_access(p_store_id integer) OWNER TO postgres;

--
-- Name: user_is_assigned_courier(integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.user_is_assigned_courier(p_order_id integer) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $$
    select exists (
        select 1
        from public.delivery_assignments da
        join public.app_users u
            on da.courier_employee_id = u.employee_id
        join public.orders o
            on da.order_id = o.order_id
        join public.employees_stores es
            on es.employee_id = u.employee_id
            and es.store_id = o.store_id
        where da.order_id = p_order_id
            and 'u_' || replace(u.username, '.', '_') = session_user
            and u.is_active = true
    );
$$;


ALTER FUNCTION public.user_is_assigned_courier(p_order_id integer) OWNER TO postgres;

--
-- Name: user_is_assigned_florist(integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.user_is_assigned_florist(p_assignment_id integer) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
    AS $$
    select exists (
        select 1
        from public.order_assignments oa
        join public.app_users u
            on oa.employee_id = u.employee_id
        join public.orders o
            on oa.order_id = o.order_id
        join public.employees_stores es
            on es.employee_id = u.employee_id
            and es.store_id = o.store_id
        where oa.assignment_id = p_assignment_id
            and 'u_' || replace(u.username, '.', '_') = session_user
            and u.is_active = true
    );
$$;


ALTER FUNCTION public.user_is_assigned_florist(p_assignment_id integer) OWNER TO postgres;

--
-- Name: validate_material_writeoff(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.validate_material_writeoff() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_batch_store integer;
    v_batch_quantity numeric(12,2);
    v_used_quantity numeric(12,2);

    v_item_order integer;
    v_item_store integer;

    v_assignment_order integer;
    v_assignment_store integer;
BEGIN

    SELECT store_id, quantity
    INTO v_batch_store, v_batch_quantity
    FROM public.inventory_batches
    WHERE batch_id = NEW.batch_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Складская партия не найдена';
    END IF;

    IF NEW.order_item_id IS NOT NULL THEN
        SELECT oi.order_id, o.store_id
        INTO v_item_order, v_item_store
        FROM public.order_items oi
        JOIN public.orders o ON o.order_id = oi.order_id
        WHERE oi.order_item_id = NEW.order_item_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Позиция заказа не найдена';
        END IF;

        IF v_item_store <> v_batch_store THEN
            RAISE EXCEPTION
                'Партия принадлежит другому магазину';
        END IF;
    END IF;

    IF NEW.assignment_id IS NOT NULL THEN
        SELECT a.order_id, o.store_id
        INTO v_assignment_order, v_assignment_store
        FROM public.order_assignments a
        JOIN public.orders o ON o.order_id = a.order_id
        WHERE a.assignment_id = NEW.assignment_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Задание флориста не найдено';
        END IF;

        IF v_assignment_store <> v_batch_store THEN
            RAISE EXCEPTION
                'Партия и задание относятся к разным магазинам';
        END IF;

        IF NEW.order_item_id IS NOT NULL
           AND v_assignment_order <> v_item_order THEN
            RAISE EXCEPTION
                'Задание флориста относится к другому заказу';
        END IF;
    END IF;

    SELECT COALESCE(SUM(quantity), 0)
    INTO v_used_quantity
    FROM public.material_writeoffs
    WHERE batch_id = NEW.batch_id
      AND (
          TG_OP = 'INSERT'
          OR writeoff_id <> NEW.writeoff_id
      );

    IF v_used_quantity + NEW.quantity > v_batch_quantity THEN
        RAISE EXCEPTION
            'Недостаточно материала в партии %. Доступно: %',
            NEW.batch_id,
            v_batch_quantity - v_used_quantity;
    END IF;

    RETURN NEW;
END;
$$;


ALTER FUNCTION public.validate_material_writeoff() OWNER TO postgres;

--
-- Name: app_roles; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.app_roles (
    role_id integer NOT NULL,
    role_name character varying(50) NOT NULL,
    description text
);


ALTER TABLE public.app_roles OWNER TO postgres;

--
-- Name: app_roles_role_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.app_roles ALTER COLUMN role_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.app_roles_role_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: app_users; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.app_users (
    user_id integer NOT NULL,
    employee_id integer NOT NULL,
    username character varying(100) NOT NULL,
    password_hash text NOT NULL,
    is_active boolean NOT NULL,
    created_at timestamp with time zone NOT NULL
);


ALTER TABLE public.app_users OWNER TO postgres;

--
-- Name: app_users_user_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.app_users ALTER COLUMN user_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.app_users_user_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: cities; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.cities (
    city_id integer NOT NULL,
    city_name character varying(100) NOT NULL
);


ALTER TABLE public.cities OWNER TO postgres;

--
-- Name: cities_city_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.cities ALTER COLUMN city_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.cities_city_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: customer_feedback; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.customer_feedback (
    feedback_id integer NOT NULL,
    order_id integer NOT NULL,
    rating smallint NOT NULL,
    comment text,
    created_at timestamp with time zone NOT NULL
);


ALTER TABLE public.customer_feedback OWNER TO postgres;

--
-- Name: customer_feedback_feedback_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.customer_feedback ALTER COLUMN feedback_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.customer_feedback_feedback_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: customers; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.customers (
    customer_id integer NOT NULL,
    last_name character varying(100) NOT NULL,
    first_name character varying(100) NOT NULL,
    middle_name character varying(100),
    phone character varying(20) NOT NULL,
    email character varying(150),
    notes text
);


ALTER TABLE public.customers OWNER TO postgres;

--
-- Name: customers_customer_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.customers ALTER COLUMN customer_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.customers_customer_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: delivery_assignments; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.delivery_assignments (
    delivery_id integer NOT NULL,
    order_id integer NOT NULL,
    courier_employee_id integer,
    scheduled_delivery_at timestamp with time zone,
    created_at timestamp with time zone NOT NULL,
    started_at timestamp with time zone,
    completed_at timestamp with time zone,
    status character varying(30) NOT NULL
);


ALTER TABLE public.delivery_assignments OWNER TO postgres;

--
-- Name: delivery_assignments_delivery_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.delivery_assignments ALTER COLUMN delivery_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.delivery_assignments_delivery_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: employee_shifts; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.employee_shifts (
    shift_id integer NOT NULL,
    employee_id integer NOT NULL,
    store_id integer NOT NULL,
    shift_start timestamp with time zone NOT NULL,
    shift_end timestamp with time zone NOT NULL,
    status character varying(20) NOT NULL,
    notes text
);


ALTER TABLE public.employee_shifts OWNER TO postgres;

--
-- Name: employee_shifts_shift_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.employee_shifts ALTER COLUMN shift_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.employee_shifts_shift_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: employees; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.employees (
    employee_id integer NOT NULL,
    last_name character varying(100) NOT NULL,
    first_name character varying(100) NOT NULL,
    middle_name character varying(100),
    position_id integer NOT NULL,
    phone character varying(20) NOT NULL,
    email character varying(150),
    salary numeric(12,2) NOT NULL,
    experience_years integer NOT NULL,
    birth_date date NOT NULL,
    notes text
);


ALTER TABLE public.employees OWNER TO postgres;

--
-- Name: employees_employee_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.employees ALTER COLUMN employee_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.employees_employee_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: employees_stores; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.employees_stores (
    employee_id integer NOT NULL,
    store_id integer NOT NULL
);


ALTER TABLE public.employees_stores OWNER TO postgres;

--
-- Name: order_assignments; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.order_assignments (
    assignment_id integer NOT NULL,
    order_id integer NOT NULL,
    employee_id integer NOT NULL,
    assigned_at timestamp with time zone NOT NULL,
    started_at timestamp with time zone,
    completed_at timestamp with time zone,
    status character varying(30) NOT NULL,
    planned_start timestamp with time zone,
    planned_end timestamp with time zone
);


ALTER TABLE public.order_assignments OWNER TO postgres;

--
-- Name: florist_performance; Type: VIEW; Schema: public; Owner: postgres
--

CREATE VIEW public.florist_performance WITH (security_invoker='true') AS
 SELECT e.employee_id,
    e.last_name,
    e.first_name,
    count(DISTINCT oa.assignment_id) AS total_assignments,
    count(DISTINCT oa.assignment_id) FILTER (WHERE ((oa.status)::text = 'completed'::text)) AS completed_assignments,
    round(avg((EXTRACT(epoch FROM (oa.completed_at - oa.started_at)) / (60)::numeric)), 2) AS avg_assembly_minutes,
    round(avg(cf.rating), 2) AS avg_customer_rating
   FROM ((public.employees e
     JOIN public.order_assignments oa ON ((e.employee_id = oa.employee_id)))
     LEFT JOIN public.customer_feedback cf ON ((oa.order_id = cf.order_id)))
  GROUP BY e.employee_id, e.last_name, e.first_name;


ALTER VIEW public.florist_performance OWNER TO postgres;

--
-- Name: inventory_batches_batch_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.inventory_batches ALTER COLUMN batch_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.inventory_batches_batch_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: job_positions; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.job_positions (
    position_id integer NOT NULL,
    position_name character varying(100) NOT NULL,
    default_salary numeric(12,2) NOT NULL,
    description text
);


ALTER TABLE public.job_positions OWNER TO postgres;

--
-- Name: job_positions_position_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.job_positions ALTER COLUMN position_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.job_positions_position_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: material_writeoffs_writeoff_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.material_writeoffs ALTER COLUMN writeoff_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.material_writeoffs_writeoff_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: materials; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.materials (
    material_id integer NOT NULL,
    material_name character varying(150) NOT NULL,
    category character varying(50) NOT NULL,
    measurement_unit character varying(20) NOT NULL,
    notes text
);


ALTER TABLE public.materials OWNER TO postgres;

--
-- Name: materials_material_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.materials ALTER COLUMN material_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.materials_material_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: order_assignments_assignment_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.order_assignments ALTER COLUMN assignment_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.order_assignments_assignment_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: order_items; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.order_items (
    order_item_id integer NOT NULL,
    order_id integer NOT NULL,
    store_product_id integer NOT NULL,
    quantity integer NOT NULL,
    unit_price numeric(12,2) NOT NULL
);


ALTER TABLE public.order_items OWNER TO postgres;

--
-- Name: order_items_order_item_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.order_items ALTER COLUMN order_item_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.order_items_order_item_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: orders; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.orders (
    order_id integer NOT NULL,
    customer_id integer,
    store_id integer NOT NULL,
    order_type character varying(20) NOT NULL,
    order_date timestamp with time zone NOT NULL,
    requested_time timestamp with time zone,
    delivery_address character varying(255),
    status character varying(30) NOT NULL,
    special_requests text
);


ALTER TABLE public.orders OWNER TO postgres;

--
-- Name: order_totals; Type: VIEW; Schema: public; Owner: postgres
--

CREATE VIEW public.order_totals WITH (security_invoker='true') AS
 SELECT o.order_id,
    o.store_id,
    o.status,
    COALESCE(sum(((oi.quantity)::numeric * oi.unit_price)), (0)::numeric) AS total_amount
   FROM (public.orders o
     LEFT JOIN public.order_items oi ON ((o.order_id = oi.order_id)))
  GROUP BY o.order_id, o.store_id, o.status;


ALTER VIEW public.order_totals OWNER TO postgres;

--
-- Name: orders_order_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.orders ALTER COLUMN order_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.orders_order_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: products_product_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.products ALTER COLUMN product_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.products_product_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: purchase_requests; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.purchase_requests (
    request_id integer NOT NULL,
    store_id integer NOT NULL,
    material_id integer NOT NULL,
    requested_by_employee_id integer NOT NULL,
    quantity numeric(12,2) NOT NULL,
    request_date timestamp with time zone NOT NULL,
    status character varying(30) NOT NULL,
    notes text
);


ALTER TABLE public.purchase_requests OWNER TO postgres;

--
-- Name: purchase_requests_request_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.purchase_requests ALTER COLUMN request_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.purchase_requests_request_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: store_products_store_product_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.store_products ALTER COLUMN store_product_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.store_products_store_product_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: stores; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.stores (
    store_id integer NOT NULL,
    store_name character varying(100) NOT NULL,
    city_id integer NOT NULL,
    postal_code character varying(20) NOT NULL,
    phone character varying(20) NOT NULL,
    address character varying(255) NOT NULL
);


ALTER TABLE public.stores OWNER TO postgres;

--
-- Name: store_sales_report; Type: VIEW; Schema: public; Owner: postgres
--

CREATE VIEW public.store_sales_report WITH (security_invoker='true') AS
 SELECT s.store_id,
    count(ot.order_id) AS total_orders,
    COALESCE(sum(ot.total_amount), (0)::numeric) AS total_order_amount,
    COALESCE(sum(ot.total_amount) FILTER (WHERE ((ot.status)::text = 'delivered'::text)), (0)::numeric) AS delivered_order_amount
   FROM (public.stores s
     LEFT JOIN public.order_totals ot ON ((s.store_id = ot.store_id)))
  GROUP BY s.store_id;


ALTER VIEW public.store_sales_report OWNER TO postgres;

--
-- Name: stores_store_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.stores ALTER COLUMN store_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.stores_store_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: suppliers; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.suppliers (
    supplier_id integer NOT NULL,
    supplier_name character varying(150) NOT NULL,
    contact_last_name character varying(100),
    contact_first_name character varying(100),
    contact_middle_name character varying(100),
    phone character varying(20) NOT NULL,
    email character varying(150),
    address character varying(255),
    notes text
);


ALTER TABLE public.suppliers OWNER TO postgres;

--
-- Name: suppliers_supplier_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.suppliers ALTER COLUMN supplier_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.suppliers_supplier_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: user_roles; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.user_roles (
    user_id integer NOT NULL,
    role_id integer NOT NULL
);


ALTER TABLE public.user_roles OWNER TO postgres;

--
-- Data for Name: app_roles; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.app_roles (role_id, role_name, description) FROM stdin;
1	admin	Полный доступ к системе
2	manager	Управление заказами и сотрудниками
3	florist	Работа со сборкой букетов
4	seller	Оформление заказов
5	courier	Работа с доставками
6	analyst	Просмотр отчётов и статистики
\.


--
-- Data for Name: app_users; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.app_users (user_id, employee_id, username, password_hash, is_active, created_at) FROM stdin;
1	1	m.smirnov	$2a$12$Kb61a7ejirrglOh3ucjMLOKMGHrD6cCwBOaMFIavI244lDZKINpDa	t	2026-11-23 23:11:53.888675+03
2	2	g.romanenko	$2a$12$jN6z7aMoxgq.JdZGISLlNO8H6wKn324lTsYAV1rNpHgD0/kCkG9qu	t	2026-11-23 23:11:53.888675+03
3	3	a.litvinenko	$2a$12$fKyI0q2N8VZrusHJ5ayHZ.v/Y3XBW7zTFJEfJBGUUdacmeRpYfB/S	t	2026-11-23 23:11:53.888675+03
4	4	m.litvin	$2a$12$S9Lfl80LZIxfD4eHC26eQOcLsAmuKaJhb6F35gRDngAT9uh5gDUQe	t	2026-11-23 23:11:53.888675+03
5	10	love_trubu	postgresql:scram-sha-256	t	2026-11-28 03:22:56.401121+03
\.


--
-- Data for Name: cities; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.cities (city_id, city_name) FROM stdin;
5	Москва
6	Санкт-Петербург
\.


--
-- Data for Name: customer_feedback; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.customer_feedback (feedback_id, order_id, rating, comment, created_at) FROM stdin;
2	5	5	Доставка пришлв быстро, все гуд.	2026-11-23 23:05:40.349925+03
3	6	3	Букет понравился, но курьер немного опоздал.	2026-11-23 23:05:40.349925+03
\.


--
-- Data for Name: customers; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.customers (customer_id, last_name, first_name, middle_name, phone, email, notes) FROM stdin;
1	Горин	Геннадий	Викторович	+79990000301	ggvik@example.email	\N
2	Педчук	Дмитрий	Алексеевич	+79990000302	dmitry@example.email	\N
3	Соколова	Мария	Игоревна	+79990000303	maria@example.email	\N
4	Крутой	Артём	Викторович	+79990000304	artemkrut@example.email	\N
\.


--
-- Data for Name: delivery_assignments; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.delivery_assignments (delivery_id, order_id, courier_employee_id, scheduled_delivery_at, created_at, started_at, completed_at, status) FROM stdin;
1	5	4	2026-11-24 02:25:20.368056+03	2026-11-23 22:44:03.395693+03	2026-11-23 23:02:42.457554+03	2026-11-24 02:35:20.368056+03	completed
2	6	7	2026-11-24 03:25:20.368056+03	2026-11-23 22:44:03.395693+03	2026-11-23 23:02:42.457554+03	2026-11-24 03:35:20.368056+03	completed
\.


--
-- Data for Name: employee_shifts; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.employee_shifts (shift_id, employee_id, store_id, shift_start, shift_end, status, notes) FROM stdin;
1	1	5	2026-11-24 09:00:00+03	2026-11-24 18:00:00+03	scheduled	Смена менеджера
2	2	5	2026-11-24 09:00:00+03	2026-11-24 18:00:00+03	scheduled	Смена флориста
3	8	6	2026-11-24 09:00:00+03	2026-11-24 18:00:00+03	scheduled	Смена менеджера
4	5	6	2026-11-24 09:00:00+03	2026-11-24 18:00:00+03	scheduled	Смена флориста
5	10	7	2026-11-24 09:00:00+03	2026-11-24 18:00:00+03	scheduled	Смена менеджера
6	11	7	2026-11-24 09:00:00+03	2026-11-24 18:00:00+03	scheduled	Смена флориста
7	2	5	2026-11-28 09:00:00+03	2026-11-28 18:00:00+03	scheduled	Смена флориста
\.


--
-- Data for Name: employees; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.employees (employee_id, last_name, first_name, middle_name, position_id, phone, email, salary, experience_years, birth_date, notes) FROM stdin;
1	Смирнов	Михаил	Артемович	1	+79990000101	\N	80000.00	4	1995-02-14	\N
2	Романенко	Глеб	Викторович	2	+79990000102	\N	60000.00	4	1998-12-05	\N
3	Литвиненко	Алена	Романовна	3	+79990000103	\N	55000.00	3	1996-04-29	\N
4	Литвин	Михаил	Артемович	4	+79990000104	\N	60000.00	3	1997-11-08	\N
5	Шконка	Татьяна	Олеговна	2	+79990000105	\N	60000.00	5	1999-08-01	\N
6	Фигасе	Артём	Сергеевич	3	+79990000106	\N	55000.00	2	2000-08-22	\N
7	Белов	Никита	Романович	4	+79990000107	\N	60000.00	4	1997-04-14	\N
8	Смартфоновна	Ольга	Викторовна	1	+79990000108	\N	80000.00	7	1992-06-18	\N
9	Ким	Денис	Павлович	4	+79990000109	\N	60000.00	3	1998-10-09	\N
10	Трубникова	Ксения	Даниловна	1	+79990000110	\N	80000.00	6	1994-05-12	\N
11	Семёнова	Виктория	Дмитриевна	2	+79990000111	\N	60000.00	3	1999-03-15	\N
12	Мартынова	Полина	Максимовна	3	+79990000112	\N	55000.00	2	2001-07-24	\N
\.


--
-- Data for Name: employees_stores; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.employees_stores (employee_id, store_id) FROM stdin;
1	5
2	5
6	5
7	5
8	6
5	6
3	6
9	6
10	7
11	7
12	7
4	7
\.


--
-- Data for Name: inventory_batches; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.inventory_batches (batch_id, store_id, material_id, supplier_id, quantity, received_date, expiration_date, unit_cost) FROM stdin;
2	5	2	2	40.00	2026-11-23	2026-11-30	120.00
3	5	2	3	30.00	2026-11-23	2026-12-03	130.00
4	5	3	2	35.00	2026-11-23	2026-11-30	125.00
5	5	6	4	20.00	2026-11-23	\N	50.00
6	5	7	4	30.00	2026-11-23	\N	25.00
7	6	4	2	60.00	2026-11-23	2026-11-29	90.00
8	6	6	4	20.00	2026-11-23	\N	50.00
9	7	2	3	50.00	2026-11-23	2026-12-01	130.00
10	7	3	2	40.00	2026-11-23	2026-11-30	125.00
11	5	5	2	20.00	2026-11-23	2026-12-05	35.00
12	6	5	2	20.00	2026-11-23	2026-12-05	35.00
13	6	7	4	30.00	2026-11-23	\N	25.00
14	7	5	2	20.00	2026-11-23	2026-12-05	35.00
15	7	6	4	20.00	2026-11-23	\N	50.00
16	7	7	4	30.00	2026-11-23	\N	25.00
\.


--
-- Data for Name: job_positions; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.job_positions (position_id, position_name, default_salary, description) FROM stdin;
1	Менеджер	80000.00	\N
2	Флорист	60000.00	\N
3	Продавец	55000.00	\N
4	Курьер	60000.00	\N
\.


--
-- Data for Name: material_writeoffs; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.material_writeoffs (writeoff_id, batch_id, order_item_id, assignment_id, quantity, reason, writeoff_at, notes) FROM stdin;
3	2	4	1	10.00	assembly	2026-11-23 22:35:03.594757+03	\N
4	3	4	1	5.00	assembly	2026-11-23 22:35:03.594757+03	\N
5	11	4	1	2.00	assembly	2026-11-23 22:37:22.395959+03	\N
6	5	4	1	1.00	assembly	2026-11-23 22:37:22.395959+03	\N
7	6	4	1	1.00	assembly	2026-11-23 22:37:22.395959+03	\N
8	4	5	1	11.00	assembly	2026-11-23 22:39:48.815478+03	\N
9	5	5	1	1.00	assembly	2026-11-23 22:39:48.815478+03	\N
10	6	5	1	1.00	assembly	2026-11-23 22:39:48.815478+03	\N
11	7	6	2	30.00	assembly	2026-11-23 22:47:00.101642+03	\N
12	12	6	2	4.00	assembly	2026-11-23 22:47:00.101642+03	\N
13	8	6	2	2.00	assembly	2026-11-23 22:47:00.101642+03	\N
14	13	6	2	2.00	assembly	2026-11-23 22:47:00.101642+03	\N
15	9	7	3	15.00	assembly	2026-11-23 22:49:50.254424+03	\N
16	14	7	3	2.00	assembly	2026-11-23 22:49:50.254424+03	\N
17	15	7	3	1.00	assembly	2026-11-23 22:49:50.254424+03	\N
18	16	7	3	1.00	assembly	2026-11-23 22:49:50.254424+03	\N
19	10	8	3	11.00	assembly	2026-11-23 22:49:50.254424+03	\N
20	15	8	3	1.00	assembly	2026-11-23 22:49:50.254424+03	\N
21	16	8	3	1.00	assembly	2026-11-23 22:49:50.254424+03	\N
22	2	9	4	15.00	assembly	2026-11-23 23:01:18.031708+03	\N
23	11	9	4	2.00	assembly	2026-11-23 23:01:18.031708+03	\N
24	5	9	4	1.00	assembly	2026-11-23 23:01:18.031708+03	\N
25	6	9	4	1.00	assembly	2026-11-23 23:01:18.031708+03	\N
\.


--
-- Data for Name: materials; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.materials (material_id, material_name, category, measurement_unit, notes) FROM stdin;
2	Роза красная	flower	шт	\N
3	Роза белая	flower	шт	\N
4	Тюльпан	flower	шт	\N
5	Эвкалипт	greenery	шт	\N
6	Упаковочная бумага	packaging	шт	\N
7	Атласная лента	ribbon	м	\N
\.


--
-- Data for Name: order_assignments; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.order_assignments (assignment_id, order_id, employee_id, assigned_at, started_at, completed_at, status, planned_start, planned_end) FROM stdin;
1	3	2	2026-11-23 22:31:38.334771+03	2026-11-23 22:33:47.413328+03	2026-11-23 22:41:24.535699+03	completed	2026-11-23 22:41:38.334771+03	2026-11-23 23:11:38.334771+03
2	4	5	2026-11-23 22:31:38.334771+03	2026-11-23 22:45:17.534041+03	2026-11-23 22:48:04.770147+03	completed	2026-11-23 22:46:38.334771+03	2026-11-23 23:16:38.334771+03
3	5	11	2026-11-23 22:31:38.334771+03	2026-11-23 22:45:17.534041+03	2026-11-23 22:50:31.805738+03	completed	2026-11-23 22:51:38.334771+03	2026-11-23 23:31:38.334771+03
4	6	2	2026-11-23 22:31:38.334771+03	2026-11-23 22:45:17.534041+03	2026-11-23 23:01:53.666556+03	completed	2026-11-23 23:21:38.334771+03	2026-11-23 23:51:38.334771+03
\.


--
-- Data for Name: order_items; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.order_items (order_item_id, order_id, store_product_id, quantity, unit_price) FROM stdin;
4	3	4	1	3200.00
5	3	5	1	2800.00
6	4	6	2	2400.00
7	5	7	1	3500.00
8	5	8	1	3000.00
9	6	4	1	3200.00
10	7	5	1	2800.00
\.


--
-- Data for Name: orders; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.orders (order_id, customer_id, store_id, order_type, order_date, requested_time, delivery_address, status, special_requests) FROM stdin;
3	1	5	pickup	2026-11-23 22:25:20.368056+03	2026-11-24 00:25:20.368056+03	\N	ready	\N
4	2	6	pickup	2026-11-23 22:25:20.368056+03	2026-11-24 01:25:20.368056+03	\N	ready	\N
5	3	7	delivery	2026-11-23 22:25:20.368056+03	2026-11-24 02:25:20.368056+03	Санкт-Петербург, Невский проспект, 10	delivered	\N
6	4	5	delivery	2026-11-23 22:25:20.368056+03	2026-11-24 03:25:20.368056+03	Москва, улица Арбат, 15	delivered	\N
7	1	5	pickup	2026-11-26 19:02:20.89689+03	\N	\N	new	\N
\.


--
-- Data for Name: product_materials; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.product_materials (product_id, material_id, quantity_required) FROM stdin;
3	2	15.00
3	5	2.00
3	6	1.00
3	7	1.00
4	3	11.00
4	6	1.00
4	7	1.00
5	4	15.00
5	5	2.00
5	6	1.00
5	7	1.00
6	2	7.00
6	3	8.00
6	5	2.00
6	6	1.00
6	7	1.00
\.


--
-- Data for Name: products; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.products (product_id, product_name, category, assembly_time_minutes, notes) FROM stdin;
3	Букет из красных роз	bouquet	20	\N
4	Букет из белых роз	bouquet	20	\N
5	Букет из тюльпанов	bouquet	15	\N
6	Букет Розовый микс	bouquet	30	\N
\.


--
-- Data for Name: purchase_requests; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.purchase_requests (request_id, store_id, material_id, requested_by_employee_id, quantity, request_date, status, notes) FROM stdin;
1	5	2	1	50.00	2026-11-24 00:27:58.767954+03	pending	Закупка красных роз для магазина на Тверской
2	6	4	8	40.00	2026-11-24 00:27:58.767954+03	pending	Закупка тюльпанов для магазина на Арбате
3	7	3	10	30.00	2026-11-24 00:27:58.767954+03	pending	Закупка белых роз для магазина на Невском
\.


--
-- Data for Name: store_products; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.store_products (store_product_id, store_id, product_id, price) FROM stdin;
4	5	3	3200.00
5	5	4	2800.00
6	6	5	2400.00
7	7	3	3500.00
8	7	4	3000.00
\.


--
-- Data for Name: stores; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.stores (store_id, store_name, city_id, postal_code, phone, address) FROM stdin;
5	Цветочный магазин на Тверской	5	125009	+79990000001	Тверская улица, 15
6	Цветочный магазин на Арбате	5	119002	+79990000002	улица Арбат, 20
7	Цветочный магазин на Невском	6	191186	+79990000003	Невский проспект, 35
\.


--
-- Data for Name: suppliers; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.suppliers (supplier_id, supplier_name, contact_last_name, contact_first_name, contact_middle_name, phone, email, address, notes) FROM stdin;
2	ФлораОпт	Гудков	Сергей	Евгеньвич	+79990000201	info@floraopt.email	Москва, Цветочная улица, 10	\N
3	РозаТрейд	Каплина	Елена	Андреевна	+79990000202	sales@rozatrade.email	Санкт-Петербург, Садовая улица, 25	\N
4	БукетСнаб	Дворянов	Александр	Игоревич	+79990000203	office@buketsnab.email	Москва, улица Лесная, 15	\N
\.


--
-- Data for Name: user_roles; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.user_roles (user_id, role_id) FROM stdin;
1	2
2	3
3	4
4	5
5	3
\.


--
-- Name: app_roles_role_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.app_roles_role_id_seq', 6, true);


--
-- Name: app_users_user_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.app_users_user_id_seq', 5, true);


--
-- Name: cities_city_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.cities_city_id_seq', 6, true);


--
-- Name: customer_feedback_feedback_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.customer_feedback_feedback_id_seq', 3, true);


--
-- Name: customers_customer_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.customers_customer_id_seq', 4, true);


--
-- Name: delivery_assignments_delivery_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.delivery_assignments_delivery_id_seq', 7, true);


--
-- Name: employee_shifts_shift_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.employee_shifts_shift_id_seq', 7, true);


--
-- Name: employees_employee_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.employees_employee_id_seq', 19, true);


--
-- Name: inventory_batches_batch_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.inventory_batches_batch_id_seq', 16, true);


--
-- Name: job_positions_position_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.job_positions_position_id_seq', 4, true);


--
-- Name: material_writeoffs_writeoff_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.material_writeoffs_writeoff_id_seq', 43, true);


--
-- Name: materials_material_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.materials_material_id_seq', 7, true);


--
-- Name: order_assignments_assignment_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.order_assignments_assignment_id_seq', 12, true);


--
-- Name: order_items_order_item_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.order_items_order_item_id_seq', 12, true);


--
-- Name: orders_order_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.orders_order_id_seq', 9, true);


--
-- Name: products_product_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.products_product_id_seq', 6, true);


--
-- Name: purchase_requests_request_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.purchase_requests_request_id_seq', 3, true);


--
-- Name: store_products_store_product_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.store_products_store_product_id_seq', 8, true);


--
-- Name: stores_store_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.stores_store_id_seq', 7, true);


--
-- Name: suppliers_supplier_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.suppliers_supplier_id_seq', 4, true);


--
-- Name: app_roles app_roles_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.app_roles
    ADD CONSTRAINT app_roles_pkey PRIMARY KEY (role_id);


--
-- Name: app_users app_users_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.app_users
    ADD CONSTRAINT app_users_pkey PRIMARY KEY (user_id);


--
-- Name: cities cities_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.cities
    ADD CONSTRAINT cities_pkey PRIMARY KEY (city_id);


--
-- Name: customer_feedback customer_feedback_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.customer_feedback
    ADD CONSTRAINT customer_feedback_pkey PRIMARY KEY (feedback_id);


--
-- Name: customers customers_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.customers
    ADD CONSTRAINT customers_pkey PRIMARY KEY (customer_id);


--
-- Name: delivery_assignments delivery_assignments_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.delivery_assignments
    ADD CONSTRAINT delivery_assignments_pkey PRIMARY KEY (delivery_id);


--
-- Name: employee_shifts employee_shifts_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.employee_shifts
    ADD CONSTRAINT employee_shifts_pkey PRIMARY KEY (shift_id);


--
-- Name: employees employees_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.employees
    ADD CONSTRAINT employees_pkey PRIMARY KEY (employee_id);


--
-- Name: employees_stores employees_stores_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.employees_stores
    ADD CONSTRAINT employees_stores_pkey PRIMARY KEY (employee_id, store_id);


--
-- Name: inventory_batches inventory_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.inventory_batches
    ADD CONSTRAINT inventory_batches_pkey PRIMARY KEY (batch_id);


--
-- Name: job_positions job_positions_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.job_positions
    ADD CONSTRAINT job_positions_pkey PRIMARY KEY (position_id);


--
-- Name: material_writeoffs material_writeoffs_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.material_writeoffs
    ADD CONSTRAINT material_writeoffs_pkey PRIMARY KEY (writeoff_id);


--
-- Name: materials materials_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.materials
    ADD CONSTRAINT materials_pkey PRIMARY KEY (material_id);


--
-- Name: order_assignments order_assignments_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.order_assignments
    ADD CONSTRAINT order_assignments_pkey PRIMARY KEY (assignment_id);


--
-- Name: order_items order_items_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.order_items
    ADD CONSTRAINT order_items_pkey PRIMARY KEY (order_item_id);


--
-- Name: orders orders_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.orders
    ADD CONSTRAINT orders_pkey PRIMARY KEY (order_id);


--
-- Name: product_materials product_materials_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.product_materials
    ADD CONSTRAINT product_materials_pkey PRIMARY KEY (product_id, material_id);


--
-- Name: products products_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.products
    ADD CONSTRAINT products_pkey PRIMARY KEY (product_id);


--
-- Name: purchase_requests purchase_requests_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.purchase_requests
    ADD CONSTRAINT purchase_requests_pkey PRIMARY KEY (request_id);


--
-- Name: store_products store_products_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.store_products
    ADD CONSTRAINT store_products_pkey PRIMARY KEY (store_product_id);


--
-- Name: stores stores_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.stores
    ADD CONSTRAINT stores_pkey PRIMARY KEY (store_id);


--
-- Name: suppliers suppliers_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.suppliers
    ADD CONSTRAINT suppliers_pkey PRIMARY KEY (supplier_id);


--
-- Name: order_items uq_order_items_order_product; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.order_items
    ADD CONSTRAINT uq_order_items_order_product UNIQUE (order_id, store_product_id);


--
-- Name: store_products uq_store_products_store_product; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.store_products
    ADD CONSTRAINT uq_store_products_store_product UNIQUE (store_id, product_id);


--
-- Name: user_roles user_roles_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_pkey PRIMARY KEY (user_id, role_id);


--
-- Name: idx_app_users_username; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_app_users_username ON public.app_users USING btree (username);


--
-- Name: idx_assignments_employee_status; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_assignments_employee_status ON public.order_assignments USING btree (employee_id, status);


--
-- Name: idx_deliveries_courier_status; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_deliveries_courier_status ON public.delivery_assignments USING btree (courier_employee_id, status);


--
-- Name: idx_feedback_order; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_feedback_order ON public.customer_feedback USING btree (order_id);


--
-- Name: idx_inventory_expiration; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_inventory_expiration ON public.inventory_batches USING btree (expiration_date);


--
-- Name: idx_inventory_store_material; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_inventory_store_material ON public.inventory_batches USING btree (store_id, material_id);


--
-- Name: idx_orders_customer; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_orders_customer ON public.orders USING btree (customer_id);


--
-- Name: idx_orders_store_status; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_orders_store_status ON public.orders USING btree (store_id, status);


--
-- Name: idx_requests_store_status; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_requests_store_status ON public.purchase_requests USING btree (store_id, status);


--
-- Name: idx_writeoffs_batch; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_writeoffs_batch ON public.material_writeoffs USING btree (batch_id);


--
-- Name: employees_stores fs_employee_city; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER fs_employee_city BEFORE INSERT OR UPDATE ON public.employees_stores FOR EACH ROW EXECUTE FUNCTION public.fs_employee_city_guard();


--
-- Name: inventory_batches fs_inventory_validate; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER fs_inventory_validate BEFORE INSERT OR UPDATE ON public.inventory_batches FOR EACH ROW EXECUTE FUNCTION public.fs_inventory_guard();


--
-- Name: order_items fs_item_validate; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER fs_item_validate BEFORE INSERT OR DELETE OR UPDATE ON public.order_items FOR EACH ROW EXECUTE FUNCTION public.fs_item_guard();


--
-- Name: order_items fs_items_nonempty; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE CONSTRAINT TRIGGER fs_items_nonempty AFTER INSERT OR DELETE OR UPDATE ON public.order_items DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.fs_order_not_empty();


--
-- Name: orders fs_order_nonempty; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE CONSTRAINT TRIGGER fs_order_nonempty AFTER INSERT OR UPDATE ON public.orders DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.fs_order_not_empty();


--
-- Name: orders fs_order_validate; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER fs_order_validate BEFORE INSERT OR UPDATE ON public.orders FOR EACH ROW EXECUTE FUNCTION public.fs_order_guard();


--
-- Name: purchase_requests fs_purchase_validate; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER fs_purchase_validate BEFORE INSERT OR UPDATE ON public.purchase_requests FOR EACH ROW EXECUTE FUNCTION public.fs_purchase_guard();


--
-- Name: employee_shifts fs_shift_validate; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER fs_shift_validate BEFORE INSERT OR UPDATE ON public.employee_shifts FOR EACH ROW EXECUTE FUNCTION public.fs_shift_guard();


--
-- Name: stores fs_store_city; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER fs_store_city BEFORE UPDATE OF city_id ON public.stores FOR EACH ROW EXECUTE FUNCTION public.fs_employee_city_guard();


--
-- Name: order_items trg_check_order_item_store; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_check_order_item_store BEFORE INSERT OR UPDATE OF order_id, store_product_id ON public.order_items FOR EACH ROW EXECUTE FUNCTION public.check_order_item_store();


--
-- Name: orders trg_protect_order_store; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_protect_order_store BEFORE UPDATE OF store_id ON public.orders FOR EACH ROW EXECUTE FUNCTION public.prevent_store_change_with_items();


--
-- Name: store_products trg_protect_product_store; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_protect_product_store BEFORE UPDATE OF store_id ON public.store_products FOR EACH ROW EXECUTE FUNCTION public.prevent_store_change_with_items();


--
-- Name: material_writeoffs trg_validate_material_writeoff; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_validate_material_writeoff BEFORE INSERT OR UPDATE ON public.material_writeoffs FOR EACH ROW EXECUTE FUNCTION public.validate_material_writeoff();


--
-- Name: app_users app_users_employee_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.app_users
    ADD CONSTRAINT app_users_employee_id_fkey FOREIGN KEY (employee_id) REFERENCES public.employees(employee_id) NOT VALID;


--
-- Name: customer_feedback customer_feedback_order_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.customer_feedback
    ADD CONSTRAINT customer_feedback_order_id_fkey FOREIGN KEY (order_id) REFERENCES public.orders(order_id) NOT VALID;


--
-- Name: delivery_assignments delivery_assignments_courier_employee_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.delivery_assignments
    ADD CONSTRAINT delivery_assignments_courier_employee_id_fkey FOREIGN KEY (courier_employee_id) REFERENCES public.employees(employee_id) NOT VALID;


--
-- Name: delivery_assignments delivery_assignments_order_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.delivery_assignments
    ADD CONSTRAINT delivery_assignments_order_id_fkey FOREIGN KEY (order_id) REFERENCES public.orders(order_id) NOT VALID;


--
-- Name: employee_shifts employee_shifts_employee_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.employee_shifts
    ADD CONSTRAINT employee_shifts_employee_id_fkey FOREIGN KEY (employee_id) REFERENCES public.employees(employee_id) NOT VALID;


--
-- Name: employee_shifts employee_shifts_store_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.employee_shifts
    ADD CONSTRAINT employee_shifts_store_id_fkey FOREIGN KEY (store_id) REFERENCES public.stores(store_id) NOT VALID;


--
-- Name: employees_stores employees_stores_employee_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.employees_stores
    ADD CONSTRAINT employees_stores_employee_id_fkey FOREIGN KEY (employee_id) REFERENCES public.employees(employee_id) NOT VALID;


--
-- Name: employees_stores employees_stores_store_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.employees_stores
    ADD CONSTRAINT employees_stores_store_id_fkey FOREIGN KEY (store_id) REFERENCES public.stores(store_id) NOT VALID;


--
-- Name: employees fk_employees_position; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.employees
    ADD CONSTRAINT fk_employees_position FOREIGN KEY (position_id) REFERENCES public.job_positions(position_id);


--
-- Name: stores fk_stores_city; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.stores
    ADD CONSTRAINT fk_stores_city FOREIGN KEY (city_id) REFERENCES public.cities(city_id);


--
-- Name: material_writeoffs fk_writeoffs_assignment; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.material_writeoffs
    ADD CONSTRAINT fk_writeoffs_assignment FOREIGN KEY (assignment_id) REFERENCES public.order_assignments(assignment_id);


--
-- Name: material_writeoffs fk_writeoffs_batch; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.material_writeoffs
    ADD CONSTRAINT fk_writeoffs_batch FOREIGN KEY (batch_id) REFERENCES public.inventory_batches(batch_id);


--
-- Name: material_writeoffs fk_writeoffs_order_item; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.material_writeoffs
    ADD CONSTRAINT fk_writeoffs_order_item FOREIGN KEY (order_item_id) REFERENCES public.order_items(order_item_id);


--
-- Name: inventory_batches inventory_batches_material_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.inventory_batches
    ADD CONSTRAINT inventory_batches_material_id_fkey FOREIGN KEY (material_id) REFERENCES public.materials(material_id) NOT VALID;


--
-- Name: inventory_batches inventory_batches_store_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.inventory_batches
    ADD CONSTRAINT inventory_batches_store_id_fkey FOREIGN KEY (store_id) REFERENCES public.stores(store_id) NOT VALID;


--
-- Name: inventory_batches inventory_batches_supplier_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.inventory_batches
    ADD CONSTRAINT inventory_batches_supplier_id_fkey FOREIGN KEY (supplier_id) REFERENCES public.suppliers(supplier_id) NOT VALID;


--
-- Name: order_assignments order_assignments_employee_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.order_assignments
    ADD CONSTRAINT order_assignments_employee_id_fkey FOREIGN KEY (employee_id) REFERENCES public.employees(employee_id) NOT VALID;


--
-- Name: order_assignments order_assignments_order_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.order_assignments
    ADD CONSTRAINT order_assignments_order_id_fkey FOREIGN KEY (order_id) REFERENCES public.orders(order_id) NOT VALID;


--
-- Name: order_items order_items_order_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.order_items
    ADD CONSTRAINT order_items_order_id_fkey FOREIGN KEY (order_id) REFERENCES public.orders(order_id) NOT VALID;


--
-- Name: order_items order_items_store_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.order_items
    ADD CONSTRAINT order_items_store_product_id_fkey FOREIGN KEY (store_product_id) REFERENCES public.store_products(store_product_id) NOT VALID;


--
-- Name: orders orders_customer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.orders
    ADD CONSTRAINT orders_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES public.customers(customer_id) NOT VALID;


--
-- Name: orders orders_store_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.orders
    ADD CONSTRAINT orders_store_id_fkey FOREIGN KEY (store_id) REFERENCES public.stores(store_id) NOT VALID;


--
-- Name: product_materials product_materials_material_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.product_materials
    ADD CONSTRAINT product_materials_material_id_fkey FOREIGN KEY (material_id) REFERENCES public.materials(material_id) NOT VALID;


--
-- Name: product_materials product_materials_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.product_materials
    ADD CONSTRAINT product_materials_product_id_fkey FOREIGN KEY (product_id) REFERENCES public.products(product_id) NOT VALID;


--
-- Name: purchase_requests purchase_requests_material_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.purchase_requests
    ADD CONSTRAINT purchase_requests_material_id_fkey FOREIGN KEY (material_id) REFERENCES public.materials(material_id) NOT VALID;


--
-- Name: purchase_requests purchase_requests_requested_by_employee_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.purchase_requests
    ADD CONSTRAINT purchase_requests_requested_by_employee_id_fkey FOREIGN KEY (requested_by_employee_id) REFERENCES public.employees(employee_id) NOT VALID;


--
-- Name: purchase_requests purchase_requests_store_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.purchase_requests
    ADD CONSTRAINT purchase_requests_store_id_fkey FOREIGN KEY (store_id) REFERENCES public.stores(store_id) NOT VALID;


--
-- Name: store_products store_products_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.store_products
    ADD CONSTRAINT store_products_product_id_fkey FOREIGN KEY (product_id) REFERENCES public.products(product_id) NOT VALID;


--
-- Name: store_products store_products_store_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.store_products
    ADD CONSTRAINT store_products_store_id_fkey FOREIGN KEY (store_id) REFERENCES public.stores(store_id) NOT VALID;


--
-- Name: user_roles user_roles_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.app_roles(role_id) NOT VALID;


--
-- Name: user_roles user_roles_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.app_users(user_id) NOT VALID;


--
-- Name: order_assignments assignments_admin_all; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY assignments_admin_all ON public.order_assignments TO flower_admin USING (true) WITH CHECK (true);


--
-- Name: order_assignments assignments_analyst_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY assignments_analyst_select ON public.order_assignments FOR SELECT TO flower_analyst USING (true);


--
-- Name: order_assignments assignments_florist_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY assignments_florist_select ON public.order_assignments FOR SELECT TO flower_florist USING (public.user_is_assigned_florist(assignment_id));


--
-- Name: order_assignments assignments_florist_update; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY assignments_florist_update ON public.order_assignments FOR UPDATE TO flower_florist USING (public.user_is_assigned_florist(assignment_id)) WITH CHECK (public.user_is_assigned_florist(assignment_id));


--
-- Name: order_assignments assignments_manager_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY assignments_manager_select ON public.order_assignments FOR SELECT TO flower_manager USING ((EXISTS ( SELECT 1
   FROM public.orders o
  WHERE (o.order_id = order_assignments.order_id))));


--
-- Name: customers; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.customers ENABLE ROW LEVEL SECURITY;

--
-- Name: delivery_assignments deliveries_admin_all; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY deliveries_admin_all ON public.delivery_assignments TO flower_admin USING (true) WITH CHECK (true);


--
-- Name: delivery_assignments deliveries_analyst_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY deliveries_analyst_select ON public.delivery_assignments FOR SELECT TO flower_analyst USING (true);


--
-- Name: delivery_assignments deliveries_courier_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY deliveries_courier_select ON public.delivery_assignments FOR SELECT TO flower_courier USING (public.user_is_assigned_courier(order_id));


--
-- Name: delivery_assignments deliveries_courier_update; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY deliveries_courier_update ON public.delivery_assignments FOR UPDATE TO flower_courier USING (public.user_is_assigned_courier(order_id)) WITH CHECK (public.user_is_assigned_courier(order_id));


--
-- Name: delivery_assignments deliveries_manager_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY deliveries_manager_select ON public.delivery_assignments FOR SELECT TO flower_manager USING ((EXISTS ( SELECT 1
   FROM public.orders o
  WHERE (o.order_id = delivery_assignments.order_id))));


--
-- Name: delivery_assignments; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.delivery_assignments ENABLE ROW LEVEL SECURITY;

--
-- Name: customers fs_customers_admin; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY fs_customers_admin ON public.customers TO flower_admin USING (true) WITH CHECK (true);


--
-- Name: customers fs_customers_analyst; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY fs_customers_analyst ON public.customers FOR SELECT TO flower_analyst USING (true);


--
-- Name: customers fs_customers_staff_insert; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY fs_customers_staff_insert ON public.customers FOR INSERT TO flower_manager, flower_seller WITH CHECK (true);


--
-- Name: customers fs_customers_staff_read; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY fs_customers_staff_read ON public.customers FOR SELECT TO flower_manager, flower_florist, flower_seller USING (((EXISTS ( SELECT 1
   FROM public.orders o
  WHERE (o.customer_id = customers.customer_id))) OR (NOT (EXISTS ( SELECT 1
   FROM public.fs_customer_has_orders(customers.customer_id) fs_customer_has_orders(found))))));


--
-- Name: customers fs_customers_staff_update; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY fs_customers_staff_update ON public.customers FOR UPDATE TO flower_manager, flower_seller USING (((EXISTS ( SELECT 1
   FROM public.orders o
  WHERE (o.customer_id = customers.customer_id))) OR (NOT (EXISTS ( SELECT 1
   FROM public.fs_customer_has_orders(customers.customer_id) fs_customer_has_orders(found)))))) WITH CHECK (((EXISTS ( SELECT 1
   FROM public.orders o
  WHERE (o.customer_id = customers.customer_id))) OR (NOT (EXISTS ( SELECT 1
   FROM public.fs_customer_has_orders(customers.customer_id) fs_customer_has_orders(found))))));


--
-- Name: inventory_batches fs_inventory_manager_insert; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY fs_inventory_manager_insert ON public.inventory_batches FOR INSERT TO flower_manager WITH CHECK (public.user_has_store_access(store_id));


--
-- Name: store_products fs_products_admin; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY fs_products_admin ON public.store_products TO flower_admin USING (true) WITH CHECK (true);


--
-- Name: store_products fs_products_analyst; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY fs_products_analyst ON public.store_products FOR SELECT TO flower_analyst USING (true);


--
-- Name: store_products fs_products_staff; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY fs_products_staff ON public.store_products FOR SELECT TO flower_manager, flower_florist, flower_seller USING (public.user_has_store_access(store_id));


--
-- Name: stores fs_stores_admin; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY fs_stores_admin ON public.stores TO flower_admin USING (true) WITH CHECK (true);


--
-- Name: stores fs_stores_read; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY fs_stores_read ON public.stores FOR SELECT TO flower_analyst USING (true);


--
-- Name: stores fs_stores_staff; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY fs_stores_staff ON public.stores FOR SELECT TO flower_manager, flower_florist, flower_seller, flower_courier USING (public.user_has_store_access(store_id));


--
-- Name: material_writeoffs fs_writeoff_staff_waste; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY fs_writeoff_staff_waste ON public.material_writeoffs FOR INSERT TO flower_manager, flower_florist WITH CHECK ((((reason)::text = 'waste'::text) AND (order_item_id IS NULL) AND (assignment_id IS NULL) AND (EXISTS ( SELECT 1
   FROM public.inventory_batches b
  WHERE ((b.batch_id = material_writeoffs.batch_id) AND public.user_has_store_access(b.store_id))))));


--
-- Name: inventory_batches inventory_admin_all; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY inventory_admin_all ON public.inventory_batches TO flower_admin USING (true) WITH CHECK (true);


--
-- Name: inventory_batches inventory_analyst_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY inventory_analyst_select ON public.inventory_batches FOR SELECT TO flower_analyst USING (true);


--
-- Name: inventory_batches; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.inventory_batches ENABLE ROW LEVEL SECURITY;

--
-- Name: inventory_batches inventory_florist_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY inventory_florist_select ON public.inventory_batches FOR SELECT TO flower_florist USING (public.user_has_store_access(store_id));


--
-- Name: inventory_batches inventory_manager_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY inventory_manager_select ON public.inventory_batches FOR SELECT TO flower_manager USING (public.user_has_store_access(store_id));


--
-- Name: material_writeoffs; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.material_writeoffs ENABLE ROW LEVEL SECURITY;

--
-- Name: order_assignments; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.order_assignments ENABLE ROW LEVEL SECURITY;

--
-- Name: order_items; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.order_items ENABLE ROW LEVEL SECURITY;

--
-- Name: order_items order_items_admin_all; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY order_items_admin_all ON public.order_items TO flower_admin USING (true) WITH CHECK (true);


--
-- Name: order_items order_items_analyst_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY order_items_analyst_select ON public.order_items FOR SELECT TO flower_analyst USING (true);


--
-- Name: order_items order_items_courier_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY order_items_courier_select ON public.order_items FOR SELECT TO flower_courier USING (public.user_is_assigned_courier(order_id));


--
-- Name: order_items order_items_florist_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY order_items_florist_select ON public.order_items FOR SELECT TO flower_florist USING ((EXISTS ( SELECT 1
   FROM public.orders o
  WHERE (o.order_id = order_items.order_id))));


--
-- Name: order_items order_items_manager_all; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY order_items_manager_all ON public.order_items TO flower_manager USING ((EXISTS ( SELECT 1
   FROM public.orders o
  WHERE (o.order_id = order_items.order_id)))) WITH CHECK ((EXISTS ( SELECT 1
   FROM public.orders o
  WHERE (o.order_id = order_items.order_id))));


--
-- Name: order_items order_items_seller_insert; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY order_items_seller_insert ON public.order_items FOR INSERT TO flower_seller WITH CHECK ((EXISTS ( SELECT 1
   FROM public.orders o
  WHERE (o.order_id = order_items.order_id))));


--
-- Name: order_items order_items_seller_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY order_items_seller_select ON public.order_items FOR SELECT TO flower_seller USING ((EXISTS ( SELECT 1
   FROM public.orders o
  WHERE (o.order_id = order_items.order_id))));


--
-- Name: orders; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.orders ENABLE ROW LEVEL SECURITY;

--
-- Name: orders orders_admin_all; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY orders_admin_all ON public.orders TO flower_admin USING (true) WITH CHECK (true);


--
-- Name: orders orders_analyst_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY orders_analyst_select ON public.orders FOR SELECT TO flower_analyst USING (true);


--
-- Name: orders orders_courier_access; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY orders_courier_access ON public.orders FOR SELECT TO flower_courier USING (public.user_is_assigned_courier(order_id));


--
-- Name: orders orders_florist_access; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY orders_florist_access ON public.orders FOR SELECT TO flower_florist USING (public.user_has_store_access(store_id));


--
-- Name: orders orders_manager_access; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY orders_manager_access ON public.orders TO flower_manager USING (public.user_has_store_access(store_id)) WITH CHECK (public.user_has_store_access(store_id));


--
-- Name: orders orders_seller_access; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY orders_seller_access ON public.orders TO flower_seller USING (public.user_has_store_access(store_id)) WITH CHECK (public.user_has_store_access(store_id));


--
-- Name: purchase_requests; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.purchase_requests ENABLE ROW LEVEL SECURITY;

--
-- Name: purchase_requests requests_admin_all; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY requests_admin_all ON public.purchase_requests TO flower_admin USING (true) WITH CHECK (true);


--
-- Name: purchase_requests requests_analyst_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY requests_analyst_select ON public.purchase_requests FOR SELECT TO flower_analyst USING (true);


--
-- Name: purchase_requests requests_florist_insert; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY requests_florist_insert ON public.purchase_requests FOR INSERT TO flower_florist WITH CHECK (public.user_has_store_access(store_id));


--
-- Name: purchase_requests requests_florist_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY requests_florist_select ON public.purchase_requests FOR SELECT TO flower_florist USING (public.user_has_store_access(store_id));


--
-- Name: purchase_requests requests_manager_all; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY requests_manager_all ON public.purchase_requests TO flower_manager USING (public.user_has_store_access(store_id)) WITH CHECK (public.user_has_store_access(store_id));


--
-- Name: store_products; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.store_products ENABLE ROW LEVEL SECURITY;

--
-- Name: stores; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.stores ENABLE ROW LEVEL SECURITY;

--
-- Name: material_writeoffs writeoffs_admin_all; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY writeoffs_admin_all ON public.material_writeoffs TO flower_admin USING (true) WITH CHECK (true);


--
-- Name: material_writeoffs writeoffs_analyst_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY writeoffs_analyst_select ON public.material_writeoffs FOR SELECT TO flower_analyst USING (true);


--
-- Name: material_writeoffs writeoffs_florist_insert; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY writeoffs_florist_insert ON public.material_writeoffs FOR INSERT TO flower_florist WITH CHECK ((EXISTS ( SELECT 1
   FROM (((public.inventory_batches ib
     JOIN public.order_items oi ON ((oi.order_item_id = material_writeoffs.order_item_id)))
     JOIN public.orders o ON ((o.order_id = oi.order_id)))
     JOIN public.order_assignments oa ON ((oa.assignment_id = material_writeoffs.assignment_id)))
  WHERE ((ib.batch_id = material_writeoffs.batch_id) AND (ib.store_id = o.store_id) AND (oa.order_id = o.order_id) AND public.user_has_store_access(o.store_id) AND public.user_is_assigned_florist(oa.assignment_id)))));


--
-- Name: material_writeoffs writeoffs_florist_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY writeoffs_florist_select ON public.material_writeoffs FOR SELECT TO flower_florist USING ((EXISTS ( SELECT 1
   FROM public.inventory_batches ib
  WHERE ((ib.batch_id = material_writeoffs.batch_id) AND public.user_has_store_access(ib.store_id)))));


--
-- Name: material_writeoffs writeoffs_manager_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY writeoffs_manager_select ON public.material_writeoffs FOR SELECT TO flower_manager USING ((EXISTS ( SELECT 1
   FROM public.inventory_batches ib
  WHERE ((ib.batch_id = material_writeoffs.batch_id) AND public.user_has_store_access(ib.store_id)))));


--
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: pg_database_owner
--

GRANT USAGE ON SCHEMA public TO flower_admin;
GRANT USAGE ON SCHEMA public TO flower_analyst;
GRANT USAGE ON SCHEMA public TO flower_manager;
GRANT USAGE ON SCHEMA public TO flower_florist;
GRANT USAGE ON SCHEMA public TO flower_seller;
GRANT USAGE ON SCHEMA public TO flower_courier;


--
-- Name: FUNCTION check_order_item_store(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.check_order_item_store() FROM PUBLIC;


--
-- Name: FUNCTION fs_assembly_action(p_assignment integer, p_complete boolean); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_assembly_action(p_assignment integer, p_complete boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fs_assembly_action(p_assignment integer, p_complete boolean) TO flower_admin;
GRANT ALL ON FUNCTION public.fs_assembly_action(p_assignment integer, p_complete boolean) TO flower_florist;


--
-- Name: FUNCTION fs_assert_store(p_store integer, p_write boolean); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_assert_store(p_store integer, p_write boolean) FROM PUBLIC;


--
-- Name: FUNCTION fs_assign_delivery(p_id integer, p_at timestamp with time zone); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_assign_delivery(p_id integer, p_at timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fs_assign_delivery(p_id integer, p_at timestamp with time zone) TO flower_admin;
GRANT ALL ON FUNCTION public.fs_assign_delivery(p_id integer, p_at timestamp with time zone) TO flower_manager;


--
-- Name: FUNCTION fs_assign_order(p_id integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_assign_order(p_id integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fs_assign_order(p_id integer) TO flower_admin;
GRANT ALL ON FUNCTION public.fs_assign_order(p_id integer) TO flower_manager;


--
-- Name: FUNCTION fs_basket_ok(p_store integer, p_items jsonb, p_at timestamp with time zone, p_exclude integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_basket_ok(p_store integer, p_items jsonb, p_at timestamp with time zone, p_exclude integer) FROM PUBLIC;


--
-- Name: FUNCTION fs_current_employee(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_current_employee() FROM PUBLIC;
GRANT ALL ON FUNCTION public.fs_current_employee() TO flower_admin;
GRANT ALL ON FUNCTION public.fs_current_employee() TO flower_analyst;
GRANT ALL ON FUNCTION public.fs_current_employee() TO flower_manager;
GRANT ALL ON FUNCTION public.fs_current_employee() TO flower_florist;
GRANT ALL ON FUNCTION public.fs_current_employee() TO flower_seller;
GRANT ALL ON FUNCTION public.fs_current_employee() TO flower_courier;


--
-- Name: FUNCTION fs_customer_has_orders(p_customer integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_customer_has_orders(p_customer integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fs_customer_has_orders(p_customer integer) TO flower_manager;
GRANT ALL ON FUNCTION public.fs_customer_has_orders(p_customer integer) TO flower_seller;
GRANT ALL ON FUNCTION public.fs_customer_has_orders(p_customer integer) TO flower_florist;


--
-- Name: FUNCTION fs_delete_order(p_id integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_delete_order(p_id integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fs_delete_order(p_id integer) TO flower_admin;
GRANT ALL ON FUNCTION public.fs_delete_order(p_id integer) TO flower_manager;


--
-- Name: FUNCTION fs_delivery_action(p_delivery integer, p_complete boolean); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_delivery_action(p_delivery integer, p_complete boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fs_delivery_action(p_delivery integer, p_complete boolean) TO flower_admin;
GRANT ALL ON FUNCTION public.fs_delivery_action(p_delivery integer, p_complete boolean) TO flower_courier;


--
-- Name: FUNCTION fs_employee_city_guard(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_employee_city_guard() FROM PUBLIC;


--
-- Name: FUNCTION fs_employee_names(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_employee_names() FROM PUBLIC;
GRANT ALL ON FUNCTION public.fs_employee_names() TO flower_admin;
GRANT ALL ON FUNCTION public.fs_employee_names() TO flower_analyst;
GRANT ALL ON FUNCTION public.fs_employee_names() TO flower_manager;
GRANT ALL ON FUNCTION public.fs_employee_names() TO flower_florist;
GRANT ALL ON FUNCTION public.fs_employee_names() TO flower_seller;
GRANT ALL ON FUNCTION public.fs_employee_names() TO flower_courier;


--
-- Name: FUNCTION fs_find_order_slot(p_store integer, p_items jsonb, p_requested timestamp with time zone, p_delivery boolean, p_exclude integer, p_start timestamp with time zone, p_delivery_at timestamp with time zone); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_find_order_slot(p_store integer, p_items jsonb, p_requested timestamp with time zone, p_delivery boolean, p_exclude integer, p_start timestamp with time zone, p_delivery_at timestamp with time zone) FROM PUBLIC;


--
-- Name: FUNCTION fs_inventory_guard(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_inventory_guard() FROM PUBLIC;


--
-- Name: FUNCTION fs_item_guard(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_item_guard() FROM PUBLIC;


--
-- Name: FUNCTION fs_order_guard(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_order_guard() FROM PUBLIC;


--
-- Name: FUNCTION fs_order_not_empty(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_order_not_empty() FROM PUBLIC;


--
-- Name: FUNCTION fs_order_options(p_store integer, p_items jsonb, p_requested timestamp with time zone, p_delivery boolean, p_exclude integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_order_options(p_store integer, p_items jsonb, p_requested timestamp with time zone, p_delivery boolean, p_exclude integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fs_order_options(p_store integer, p_items jsonb, p_requested timestamp with time zone, p_delivery boolean, p_exclude integer) TO flower_admin;
GRANT ALL ON FUNCTION public.fs_order_options(p_store integer, p_items jsonb, p_requested timestamp with time zone, p_delivery boolean, p_exclude integer) TO flower_manager;
GRANT ALL ON FUNCTION public.fs_order_options(p_store integer, p_items jsonb, p_requested timestamp with time zone, p_delivery boolean, p_exclude integer) TO flower_seller;


--
-- Name: FUNCTION fs_order_status(p_id integer, p_status text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_order_status(p_id integer, p_status text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fs_order_status(p_id integer, p_status text) TO flower_admin;
GRANT ALL ON FUNCTION public.fs_order_status(p_id integer, p_status text) TO flower_manager;


--
-- Name: FUNCTION fs_prepare_order_edit(p_id integer, p_version text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_prepare_order_edit(p_id integer, p_version text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fs_prepare_order_edit(p_id integer, p_version text) TO flower_admin;
GRANT ALL ON FUNCTION public.fs_prepare_order_edit(p_id integer, p_version text) TO flower_manager;


--
-- Name: FUNCTION fs_purchase_guard(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_purchase_guard() FROM PUBLIC;


--
-- Name: FUNCTION fs_purchase_status(p_id integer, p_status text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_purchase_status(p_id integer, p_status text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fs_purchase_status(p_id integer, p_status text) TO flower_admin;
GRANT ALL ON FUNCTION public.fs_purchase_status(p_id integer, p_status text) TO flower_manager;


--
-- Name: FUNCTION fs_register_user(p_employee integer, p_login text, p_password text, p_role text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_register_user(p_employee integer, p_login text, p_password text, p_role text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fs_register_user(p_employee integer, p_login text, p_password text, p_role text) TO flower_admin;


--
-- Name: FUNCTION fs_schedule_order(p_id integer, p_start timestamp with time zone); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_schedule_order(p_id integer, p_start timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fs_schedule_order(p_id integer, p_start timestamp with time zone) TO flower_admin;
GRANT ALL ON FUNCTION public.fs_schedule_order(p_id integer, p_start timestamp with time zone) TO flower_manager;
GRANT ALL ON FUNCTION public.fs_schedule_order(p_id integer, p_start timestamp with time zone) TO flower_seller;


--
-- Name: FUNCTION fs_schedule_order(p_id integer, p_start timestamp with time zone, p_delivery_at timestamp with time zone); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_schedule_order(p_id integer, p_start timestamp with time zone, p_delivery_at timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fs_schedule_order(p_id integer, p_start timestamp with time zone, p_delivery_at timestamp with time zone) TO flower_admin;
GRANT ALL ON FUNCTION public.fs_schedule_order(p_id integer, p_start timestamp with time zone, p_delivery_at timestamp with time zone) TO flower_manager;
GRANT ALL ON FUNCTION public.fs_schedule_order(p_id integer, p_start timestamp with time zone, p_delivery_at timestamp with time zone) TO flower_seller;


--
-- Name: FUNCTION fs_set_user_role(p_user integer, p_role text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_set_user_role(p_user integer, p_role text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fs_set_user_role(p_user integer, p_role text) TO flower_admin;


--
-- Name: FUNCTION fs_shift_guard(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_shift_guard() FROM PUBLIC;


--
-- Name: FUNCTION fs_writeoff_waste(p_batch integer, p_quantity numeric, p_notes text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.fs_writeoff_waste(p_batch integer, p_quantity numeric, p_notes text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fs_writeoff_waste(p_batch integer, p_quantity numeric, p_notes text) TO flower_admin;
GRANT ALL ON FUNCTION public.fs_writeoff_waste(p_batch integer, p_quantity numeric, p_notes text) TO flower_manager;
GRANT ALL ON FUNCTION public.fs_writeoff_waste(p_batch integer, p_quantity numeric, p_notes text) TO flower_florist;


--
-- Name: FUNCTION get_alternative_stores(p_store_product_id integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.get_alternative_stores(p_store_product_id integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.get_alternative_stores(p_store_product_id integer) TO flower_manager;
GRANT ALL ON FUNCTION public.get_alternative_stores(p_store_product_id integer) TO flower_seller;


--
-- Name: FUNCTION get_assembly_time(p_store_product_id integer, p_requested_start timestamp with time zone); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.get_assembly_time(p_store_product_id integer, p_requested_start timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION public.get_assembly_time(p_store_product_id integer, p_requested_start timestamp with time zone) TO flower_manager;
GRANT ALL ON FUNCTION public.get_assembly_time(p_store_product_id integer, p_requested_start timestamp with time zone) TO flower_seller;


--
-- Name: TABLE inventory_batches; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.inventory_batches TO flower_admin;
GRANT SELECT ON TABLE public.inventory_batches TO flower_analyst;
GRANT SELECT,INSERT ON TABLE public.inventory_batches TO flower_manager;
GRANT SELECT ON TABLE public.inventory_batches TO flower_florist;


--
-- Name: TABLE material_writeoffs; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.material_writeoffs TO flower_admin;
GRANT SELECT ON TABLE public.material_writeoffs TO flower_analyst;
GRANT SELECT,INSERT ON TABLE public.material_writeoffs TO flower_florist;
GRANT SELECT,INSERT ON TABLE public.material_writeoffs TO flower_manager;


--
-- Name: TABLE product_materials; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.product_materials TO flower_admin;
GRANT SELECT ON TABLE public.product_materials TO flower_analyst;
GRANT SELECT ON TABLE public.product_materials TO flower_florist;
GRANT SELECT ON TABLE public.product_materials TO flower_manager;


--
-- Name: TABLE products; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.products TO flower_admin;
GRANT SELECT ON TABLE public.products TO flower_analyst;
GRANT SELECT ON TABLE public.products TO flower_manager;
GRANT SELECT ON TABLE public.products TO flower_florist;
GRANT SELECT ON TABLE public.products TO flower_seller;


--
-- Name: TABLE store_products; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.store_products TO flower_admin;
GRANT SELECT ON TABLE public.store_products TO flower_analyst;
GRANT SELECT ON TABLE public.store_products TO flower_manager;
GRANT SELECT ON TABLE public.store_products TO flower_florist;
GRANT SELECT ON TABLE public.store_products TO flower_seller;


--
-- Name: TABLE store_product_availability; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT ON TABLE public.store_product_availability TO flower_admin;
GRANT SELECT ON TABLE public.store_product_availability TO flower_analyst;
GRANT SELECT ON TABLE public.store_product_availability TO flower_manager;
GRANT SELECT ON TABLE public.store_product_availability TO flower_florist;


--
-- Name: FUNCTION get_store_product_availability(p_store_id integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.get_store_product_availability(p_store_id integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.get_store_product_availability(p_store_id integer) TO flower_admin;
GRANT ALL ON FUNCTION public.get_store_product_availability(p_store_id integer) TO flower_analyst;
GRANT ALL ON FUNCTION public.get_store_product_availability(p_store_id integer) TO flower_manager;
GRANT ALL ON FUNCTION public.get_store_product_availability(p_store_id integer) TO flower_seller;
GRANT ALL ON FUNCTION public.get_store_product_availability(p_store_id integer) TO flower_florist;


--
-- Name: FUNCTION suggest_alternative_stores(p_store_product_id integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.suggest_alternative_stores(p_store_product_id integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.suggest_alternative_stores(p_store_product_id integer) TO flower_admin;
GRANT ALL ON FUNCTION public.suggest_alternative_stores(p_store_product_id integer) TO flower_analyst;


--
-- Name: FUNCTION suggest_assembly_time(p_store_product_id integer, p_requested_start timestamp with time zone); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.suggest_assembly_time(p_store_product_id integer, p_requested_start timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION public.suggest_assembly_time(p_store_product_id integer, p_requested_start timestamp with time zone) TO flower_admin;
GRANT ALL ON FUNCTION public.suggest_assembly_time(p_store_product_id integer, p_requested_start timestamp with time zone) TO flower_analyst;


--
-- Name: FUNCTION user_has_store_access(p_store_id integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.user_has_store_access(p_store_id integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.user_has_store_access(p_store_id integer) TO flower_admin;
GRANT ALL ON FUNCTION public.user_has_store_access(p_store_id integer) TO flower_analyst;
GRANT ALL ON FUNCTION public.user_has_store_access(p_store_id integer) TO flower_manager;
GRANT ALL ON FUNCTION public.user_has_store_access(p_store_id integer) TO flower_florist;
GRANT ALL ON FUNCTION public.user_has_store_access(p_store_id integer) TO flower_seller;
GRANT ALL ON FUNCTION public.user_has_store_access(p_store_id integer) TO flower_courier;


--
-- Name: FUNCTION user_is_assigned_courier(p_order_id integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.user_is_assigned_courier(p_order_id integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.user_is_assigned_courier(p_order_id integer) TO flower_courier;


--
-- Name: FUNCTION user_is_assigned_florist(p_assignment_id integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.user_is_assigned_florist(p_assignment_id integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.user_is_assigned_florist(p_assignment_id integer) TO flower_florist;


--
-- Name: TABLE app_roles; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,MAINTAIN ON TABLE public.app_roles TO flower_admin;
GRANT SELECT ON TABLE public.app_roles TO flower_analyst;


--
-- Name: SEQUENCE app_roles_role_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.app_roles_role_id_seq TO flower_admin;


--
-- Name: TABLE app_users; Type: ACL; Schema: public; Owner: postgres
--

GRANT MAINTAIN ON TABLE public.app_users TO flower_admin;


--
-- Name: COLUMN app_users.user_id; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT(user_id) ON TABLE public.app_users TO flower_analyst;
GRANT SELECT(user_id) ON TABLE public.app_users TO flower_admin;


--
-- Name: COLUMN app_users.employee_id; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT(employee_id) ON TABLE public.app_users TO flower_analyst;
GRANT SELECT(employee_id) ON TABLE public.app_users TO flower_admin;


--
-- Name: COLUMN app_users.username; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT(username) ON TABLE public.app_users TO flower_analyst;
GRANT SELECT(username) ON TABLE public.app_users TO flower_admin;


--
-- Name: COLUMN app_users.is_active; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT(is_active) ON TABLE public.app_users TO flower_analyst;
GRANT SELECT(is_active) ON TABLE public.app_users TO flower_admin;


--
-- Name: COLUMN app_users.created_at; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT(created_at) ON TABLE public.app_users TO flower_analyst;
GRANT SELECT(created_at) ON TABLE public.app_users TO flower_admin;


--
-- Name: SEQUENCE app_users_user_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.app_users_user_id_seq TO flower_admin;


--
-- Name: TABLE cities; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.cities TO flower_admin;
GRANT SELECT ON TABLE public.cities TO flower_analyst;
GRANT SELECT ON TABLE public.cities TO flower_manager;
GRANT SELECT ON TABLE public.cities TO flower_florist;
GRANT SELECT ON TABLE public.cities TO flower_seller;
GRANT SELECT ON TABLE public.cities TO flower_courier;


--
-- Name: SEQUENCE cities_city_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.cities_city_id_seq TO flower_admin;


--
-- Name: TABLE customer_feedback; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.customer_feedback TO flower_admin;
GRANT SELECT ON TABLE public.customer_feedback TO flower_analyst;


--
-- Name: SEQUENCE customer_feedback_feedback_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.customer_feedback_feedback_id_seq TO flower_admin;


--
-- Name: TABLE customers; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.customers TO flower_admin;
GRANT SELECT ON TABLE public.customers TO flower_analyst;
GRANT SELECT,INSERT,UPDATE ON TABLE public.customers TO flower_manager;
GRANT SELECT,INSERT,UPDATE ON TABLE public.customers TO flower_seller;
GRANT SELECT ON TABLE public.customers TO flower_florist;


--
-- Name: SEQUENCE customers_customer_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.customers_customer_id_seq TO flower_admin;
GRANT SELECT,USAGE ON SEQUENCE public.customers_customer_id_seq TO flower_seller;
GRANT SELECT,USAGE ON SEQUENCE public.customers_customer_id_seq TO flower_manager;


--
-- Name: TABLE delivery_assignments; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.delivery_assignments TO flower_admin;
GRANT SELECT ON TABLE public.delivery_assignments TO flower_analyst;
GRANT SELECT ON TABLE public.delivery_assignments TO flower_courier;
GRANT SELECT ON TABLE public.delivery_assignments TO flower_manager;


--
-- Name: COLUMN delivery_assignments.started_at; Type: ACL; Schema: public; Owner: postgres
--

GRANT UPDATE(started_at) ON TABLE public.delivery_assignments TO flower_courier;


--
-- Name: COLUMN delivery_assignments.completed_at; Type: ACL; Schema: public; Owner: postgres
--

GRANT UPDATE(completed_at) ON TABLE public.delivery_assignments TO flower_courier;


--
-- Name: COLUMN delivery_assignments.status; Type: ACL; Schema: public; Owner: postgres
--

GRANT UPDATE(status) ON TABLE public.delivery_assignments TO flower_courier;


--
-- Name: SEQUENCE delivery_assignments_delivery_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.delivery_assignments_delivery_id_seq TO flower_admin;


--
-- Name: TABLE employee_shifts; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.employee_shifts TO flower_admin;
GRANT SELECT ON TABLE public.employee_shifts TO flower_analyst;


--
-- Name: SEQUENCE employee_shifts_shift_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.employee_shifts_shift_id_seq TO flower_admin;


--
-- Name: TABLE employees; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.employees TO flower_admin;
GRANT SELECT ON TABLE public.employees TO flower_analyst;


--
-- Name: SEQUENCE employees_employee_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.employees_employee_id_seq TO flower_admin;


--
-- Name: TABLE employees_stores; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.employees_stores TO flower_admin;
GRANT SELECT ON TABLE public.employees_stores TO flower_analyst;


--
-- Name: TABLE order_assignments; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.order_assignments TO flower_admin;
GRANT SELECT ON TABLE public.order_assignments TO flower_analyst;
GRANT SELECT ON TABLE public.order_assignments TO flower_florist;
GRANT SELECT ON TABLE public.order_assignments TO flower_manager;


--
-- Name: COLUMN order_assignments.started_at; Type: ACL; Schema: public; Owner: postgres
--

GRANT UPDATE(started_at) ON TABLE public.order_assignments TO flower_florist;


--
-- Name: COLUMN order_assignments.completed_at; Type: ACL; Schema: public; Owner: postgres
--

GRANT UPDATE(completed_at) ON TABLE public.order_assignments TO flower_florist;


--
-- Name: COLUMN order_assignments.status; Type: ACL; Schema: public; Owner: postgres
--

GRANT UPDATE(status) ON TABLE public.order_assignments TO flower_florist;


--
-- Name: TABLE florist_performance; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT ON TABLE public.florist_performance TO flower_admin;
GRANT SELECT ON TABLE public.florist_performance TO flower_analyst;


--
-- Name: SEQUENCE inventory_batches_batch_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.inventory_batches_batch_id_seq TO flower_admin;
GRANT SELECT,USAGE ON SEQUENCE public.inventory_batches_batch_id_seq TO flower_manager;


--
-- Name: TABLE job_positions; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.job_positions TO flower_admin;
GRANT SELECT ON TABLE public.job_positions TO flower_analyst;


--
-- Name: SEQUENCE job_positions_position_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.job_positions_position_id_seq TO flower_admin;


--
-- Name: SEQUENCE material_writeoffs_writeoff_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.material_writeoffs_writeoff_id_seq TO flower_admin;
GRANT SELECT,USAGE ON SEQUENCE public.material_writeoffs_writeoff_id_seq TO flower_florist;
GRANT SELECT,USAGE ON SEQUENCE public.material_writeoffs_writeoff_id_seq TO flower_manager;


--
-- Name: TABLE materials; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.materials TO flower_admin;
GRANT SELECT ON TABLE public.materials TO flower_analyst;
GRANT SELECT ON TABLE public.materials TO flower_manager;
GRANT SELECT ON TABLE public.materials TO flower_florist;


--
-- Name: SEQUENCE materials_material_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.materials_material_id_seq TO flower_admin;


--
-- Name: SEQUENCE order_assignments_assignment_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.order_assignments_assignment_id_seq TO flower_admin;


--
-- Name: TABLE order_items; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.order_items TO flower_admin;
GRANT SELECT ON TABLE public.order_items TO flower_analyst;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.order_items TO flower_manager;
GRANT SELECT ON TABLE public.order_items TO flower_florist;
GRANT SELECT,INSERT ON TABLE public.order_items TO flower_seller;
GRANT SELECT ON TABLE public.order_items TO flower_courier;


--
-- Name: SEQUENCE order_items_order_item_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.order_items_order_item_id_seq TO flower_admin;
GRANT SELECT,USAGE ON SEQUENCE public.order_items_order_item_id_seq TO flower_manager;
GRANT SELECT,USAGE ON SEQUENCE public.order_items_order_item_id_seq TO flower_seller;


--
-- Name: TABLE orders; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.orders TO flower_admin;
GRANT SELECT ON TABLE public.orders TO flower_analyst;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.orders TO flower_manager;
GRANT SELECT ON TABLE public.orders TO flower_florist;
GRANT SELECT,INSERT ON TABLE public.orders TO flower_seller;
GRANT SELECT ON TABLE public.orders TO flower_courier;


--
-- Name: COLUMN orders.status; Type: ACL; Schema: public; Owner: postgres
--

GRANT UPDATE(status) ON TABLE public.orders TO flower_seller;


--
-- Name: TABLE order_totals; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT ON TABLE public.order_totals TO flower_admin;
GRANT SELECT ON TABLE public.order_totals TO flower_analyst;
GRANT SELECT ON TABLE public.order_totals TO flower_manager;
GRANT SELECT ON TABLE public.order_totals TO flower_seller;


--
-- Name: SEQUENCE orders_order_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.orders_order_id_seq TO flower_admin;
GRANT SELECT,USAGE ON SEQUENCE public.orders_order_id_seq TO flower_manager;
GRANT SELECT,USAGE ON SEQUENCE public.orders_order_id_seq TO flower_seller;


--
-- Name: SEQUENCE products_product_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.products_product_id_seq TO flower_admin;


--
-- Name: TABLE purchase_requests; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.purchase_requests TO flower_admin;
GRANT SELECT ON TABLE public.purchase_requests TO flower_analyst;
GRANT SELECT,INSERT,UPDATE ON TABLE public.purchase_requests TO flower_manager;
GRANT SELECT,INSERT ON TABLE public.purchase_requests TO flower_florist;


--
-- Name: SEQUENCE purchase_requests_request_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.purchase_requests_request_id_seq TO flower_admin;
GRANT SELECT,USAGE ON SEQUENCE public.purchase_requests_request_id_seq TO flower_manager;
GRANT SELECT,USAGE ON SEQUENCE public.purchase_requests_request_id_seq TO flower_florist;


--
-- Name: SEQUENCE store_products_store_product_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.store_products_store_product_id_seq TO flower_admin;


--
-- Name: TABLE stores; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.stores TO flower_admin;
GRANT SELECT ON TABLE public.stores TO flower_analyst;
GRANT SELECT ON TABLE public.stores TO flower_manager;
GRANT SELECT ON TABLE public.stores TO flower_seller;
GRANT SELECT ON TABLE public.stores TO flower_courier;
GRANT SELECT ON TABLE public.stores TO flower_florist;


--
-- Name: TABLE store_sales_report; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT ON TABLE public.store_sales_report TO flower_admin;
GRANT SELECT ON TABLE public.store_sales_report TO flower_analyst;


--
-- Name: SEQUENCE stores_store_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.stores_store_id_seq TO flower_admin;


--
-- Name: TABLE suppliers; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.suppliers TO flower_admin;
GRANT SELECT ON TABLE public.suppliers TO flower_analyst;
GRANT SELECT ON TABLE public.suppliers TO flower_manager;


--
-- Name: SEQUENCE suppliers_supplier_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON SEQUENCE public.suppliers_supplier_id_seq TO flower_admin;


--
-- Name: TABLE user_roles; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,MAINTAIN ON TABLE public.user_roles TO flower_admin;
GRANT SELECT ON TABLE public.user_roles TO flower_analyst;


--
-- PostgreSQL database dump complete
--

\unrestrict lCrQ295EG9PaiJK5mXSgBRvJGZYYn1cB1apRa8tJ8F9gIlV3zLRXq6139qT0i9Q

