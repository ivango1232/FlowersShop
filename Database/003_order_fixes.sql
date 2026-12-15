-- Установка исправлений удаления, планирования заказов и проверки состава в одной транзакции.
begin;

-- Удаление нового заказа с позициями при отсутствии истории выполнения.
create or replace function public.fs_delete_order(p_id integer)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
declare
    v_order public.orders;
begin
    -- Проверка полномочий администратора или менеджера.
    if not (pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_manager','member')) then
        raise exception 'Нет права удалять заказ';
    end if;

    -- Сериализация операций с заказами, получение и блокировка доступного заказа.
    perform pg_advisory_xact_lock(73466201);
    select * into v_order from public.orders where order_id=p_id
        and (pg_has_role(session_user,'flower_admin','member') or public.user_has_store_access(store_id)) for update;
    if not found then raise exception 'Заказ недоступен'; end if;
    perform public.fs_assert_store(v_order.store_id);
    if v_order.status<>'new' then raise exception 'Удалить можно только новый заказ'; end if;

    -- Блокировка связанных назначений и позиций без ожидания занятой строки.
    perform 1 from public.order_assignments where order_id=p_id for update nowait;
    perform 1 from public.delivery_assignments where order_id=p_id for update nowait;
    perform 1 from public.order_items where order_id=p_id for update nowait;

    -- Запрет удаления при фактической сборке или доставке, списаниях либо отзывах.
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

    -- Удаление допустимых зависимых записей перед удалением самого заказа.
    delete from public.delivery_assignments where order_id=p_id;
    delete from public.order_assignments where order_id=p_id;
    delete from public.order_items where order_id=p_id;
    delete from public.orders where order_id=p_id;
-- Понятное сообщение при конфликте блокировок связанных записей.
exception when lock_not_available then
    raise exception 'Заказ сейчас изменяется другим сотрудником. Повторите попытку';
end
$$;

-- Поиск подходящего интервала сборки и доставки с учётом смен, занятости и материалов.
create or replace function public.fs_find_order_slot(p_store integer,p_items jsonb,p_requested timestamptz,
    p_delivery boolean,p_exclude integer,p_start timestamptz,p_delivery_at timestamptz)
returns table(start_at timestamptz,end_at timestamptz,florist_id integer,courier_id integer,delivery_at timestamptz,reason text)
language plpgsql stable set search_path = pg_catalog, pg_temp
as $$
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
    -- Расчёт суммарного времени сборки по количеству и рецептурному времени товаров.
    select make_interval(mins=>sum(p.assembly_time_minutes*x.quantity)::integer) into v_duration
    from jsonb_to_recordset(p_items) as x(store_product_id integer,quantity integer)
    join public.store_products sp using(store_product_id) join public.products p using(product_id);

    if v_duration is null or v_duration<=interval '0' then
        reason='У заказа нет состава с положительным временем сборки'; return next; return;
    end if;

    -- Определение рабочих интервалов флористов и занятых ими промежутков.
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
        -- Формирование кандидатов с шагом 15 минут и по границам занятых интервалов.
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
        -- Исключение пересечений и предпочтение сборки, завершающейся к желаемому времени.
        where candidate.at between sh.first_at and sh.last_at
            and not exists(select 1 from busy b where b.employee_id=sh.employee_id
                and b.first_at<candidate.at+v_duration and b.last_at>candidate.at)
        order by case when candidate.at+v_duration<=p_requested then 0 else 1 end,
            case when candidate.at+v_duration<=p_requested then candidate.at end desc,
            candidate.at,sh.employee_id
    loop
        -- Проверка свежих материалов на дату готовности с повторным использованием результата для той же даты.
        v_has_shift=true;
        if v_stock_date is distinct from v_slot.finish_at::date then
            v_stock_date=v_slot.finish_at::date;
            v_stock_ok=public.fs_basket_ok(p_store,p_items,v_slot.finish_at,p_exclude);
        end if;
        if not v_stock_ok then continue; end if;
        v_has_stock=true;

        -- Для доставки дополнительно подбирается свободный курьер; плановая длительность доставки составляет 30 минут.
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
            -- Поиск первого подходящего времени доставки без пересечения с другими назначениями.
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

        -- Возврат найденного варианта сборки и доставки.
        start_at=v_slot.at;
        end_at=v_slot.finish_at;
        florist_id=v_slot.employee_id;
        reason='Доступен весь состав заказа';
        return next; return;
    end loop;

    -- Возврат причины отсутствия подходящего варианта.
    reason=case when not v_has_shift then 'Нет свободного флориста в пределах поиска'
        when not v_has_stock then 'Недостаточно свежих материалов на весь состав с учётом резервов'
        else 'Нет свободного курьера в пределах поиска' end;
    return next;
end
$$;

-- Ограничение прямого вызова вспомогательной функции поиска.
revoke all on function public.fs_find_order_slot(integer,jsonb,timestamptz,boolean,integer,timestamptz,timestamptz) from public;

-- Подбор вариантов для исходного и других магазинов того же города.
create or replace function public.fs_order_options(p_store integer,p_items jsonb,p_requested timestamptz,p_delivery boolean,p_exclude integer default 0)
returns table(store_id integer,store_name text,start_at timestamptz,end_at timestamptz,florist_id integer,courier_id integer,
    delivery_at timestamptz,available boolean,reason text,items jsonb)
language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
declare
    v_candidate record;
    v_slot record;
    v_city integer;
begin
    -- Проверка доступа к исходному магазину и допустимости состава заказа.
    perform public.fs_assert_store(p_store,false);
    if p_items is null or jsonb_typeof(p_items)<>'array' then raise exception 'Добавьте позиции заказа'; end if;
    if jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Добавьте от 1 до 100 позиций заказа'; end if;
    if exists(select 1 from jsonb_to_recordset(p_items) as x(store_product_id integer,quantity integer)
        left join public.store_products sp using(store_product_id)
        where sp.store_id is distinct from p_store or x.quantity is null or x.quantity not between 1 and 1000) then
        raise exception 'Состав заказа содержит недопустимое количество или товар другого магазина';
    end if;
    -- Проверка принадлежности редактируемого заказа исходному магазину.
    if p_exclude<>0 and not exists(select 1 from public.orders o where o.order_id=p_exclude and o.store_id=p_store) then
        raise exception 'Редактируемый заказ недоступен';
    end if;

    -- Перебор магазинов города с приоритетом исходного магазина.
    select s.city_id into v_city from public.stores s where s.store_id=p_store;
    for v_candidate in
        select s.store_id,concat_ws(', ',c.city_name,s.address) as address
        from public.stores s join public.cities c using(city_id)
        where s.city_id=v_city
        order by (s.store_id=p_store) desc,s.store_id
    loop
        store_id=v_candidate.store_id;
        store_name=v_candidate.address;
        -- Сопоставление товаров исходного заказа с ассортиментом рассматриваемого магазина.
        select jsonb_agg(jsonb_build_object('store_product_id',target.store_product_id,'quantity',x.quantity)) into items
        from jsonb_to_recordset(p_items) as x(store_product_id integer,quantity integer)
        join public.store_products source on source.store_product_id=x.store_product_id
        left join public.store_products target on target.product_id=source.product_id and target.store_id=v_candidate.store_id;
        if exists(select 1 from jsonb_array_elements(items) x where x->>'store_product_id' is null) then continue; end if;

        -- Расчёт доступного интервала для полного состава заказа.
        select * into v_slot from public.fs_find_order_slot(store_id,items,p_requested,p_delivery,p_exclude,null,null);
        start_at=v_slot.start_at;
        end_at=v_slot.end_at;
        florist_id=v_slot.florist_id;
        courier_id=v_slot.courier_id;
        delivery_at=v_slot.delivery_at;
        available=start_at is not null;
        reason=v_slot.reason;
        -- Для альтернативных магазинов возвращаются только доступные варианты; чужие идентификаторы сотрудников и позиций скрываются.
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

-- Назначение сборки и доставки с отдельными параметрами начала сборки и времени доставки.
create or replace function public.fs_schedule_order(p_id integer,p_start timestamptz,p_delivery_at timestamptz)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
declare
    v_order public.orders;
    v_items jsonb;
    v_slot record;
    v_assignment integer;
begin
    -- Проверка полномочий, блокировка заказа и ограничение действий продавца.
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

    -- Получение состава и повторная проверка выбранного интервала и согласованного времени.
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

    -- Создание или обновление назначения флориста.
    select assignment_id into v_assignment from public.order_assignments
    where order_id=p_id and status not in ('cancelled','canceled') order by assignment_id limit 1 for update;
    if found then
        update public.order_assignments set employee_id=v_slot.florist_id,planned_start=v_slot.start_at,planned_end=v_slot.end_at
        where assignment_id=v_assignment;
    else
        insert into public.order_assignments(order_id,employee_id,assigned_at,status,planned_start,planned_end)
        values(p_id,v_slot.florist_id,now(),'assigned',v_slot.start_at,v_slot.end_at);
    end if;
    -- Создание или обновление назначения курьера; для самовывоза прежнее активное назначение отменяется.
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

-- Ограничение вызова новой версии функции тремя прикладными ролями.
revoke all on function public.fs_schedule_order(integer,timestamptz,timestamptz) from public;
grant execute on function public.fs_schedule_order(integer,timestamptz,timestamptz) to flower_admin,flower_manager,flower_seller;

-- Совместимость со старой сигнатурой: вызов новой функции без фиксированного времени доставки.
create or replace function public.fs_schedule_order(p_id integer,p_start timestamptz)
returns void language sql security definer set search_path = pg_catalog, pg_temp
as $$
    select public.fs_schedule_order(p_id,p_start,null::timestamptz)
$$;

-- Назначение сборки администратором или менеджером через обновлённую функцию планирования.
create or replace function public.fs_assign_order(p_id integer)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
begin
    if not (pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_manager','member')) then
        raise exception 'Нет права назначать сборку';
    end if;
    perform public.fs_schedule_order(p_id,null::timestamptz);
end
$$;

-- Обновлённая отложенная проверка непустого состава и наличия материалов.
create or replace function public.fs_order_not_empty()
returns trigger language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
declare
    v_id integer;
    v_order public.orders;
    v_items jsonb;
    v_assembly_end timestamptz;
begin
    -- Определение заказа по событию триггера; удалённые и отменённые заказы не проверяются.
    if tg_table_name='order_items' and tg_op='DELETE' then v_id=old.order_id; else v_id=new.order_id; end if;
    select * into v_order from public.orders where order_id=v_id;
    if not found or v_order.status='cancelled' then return null; end if;

    -- Проверка наличия позиций и свежих материалов на момент сборки с учётом резервов.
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

-- Фиксация исправлений.
commit;
