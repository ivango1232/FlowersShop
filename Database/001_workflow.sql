-- Установка функций, триггеров и правил доступа для рабочих операций приложения.
begin;

-- Определение сотрудника по имени активного пользователя текущего сеанса.
create function public.fs_current_employee()
returns integer language sql stable security definer
set search_path = pg_catalog, pg_temp
as $$
    select u.employee_id from public.app_users u
    where 'u_' || replace(u.username,'.','_') = session_user and u.is_active
    order by u.user_id limit 1
$$;

-- Получение ФИО и должностей сотрудников в пределах предусмотренной видимости.
create function public.fs_employee_names()
returns table(employee_id integer,full_name text,position_name text)
language sql stable security definer set search_path = pg_catalog, pg_temp
as $$
    select e.employee_id,concat_ws(' ',e.last_name,e.first_name,e.middle_name),jp.position_name::text
    from public.employees e join public.job_positions jp using(position_id)
    where pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_analyst','member')
        or e.employee_id=public.fs_current_employee()
        or (not pg_has_role(session_user,'flower_courier','member') and exists(
            select 1 from public.employees_stores es where es.employee_id=e.employee_id and public.user_has_store_access(es.store_id)))
$$;

-- Общая проверка существования магазина и полномочий вызывающего пользователя.
create function public.fs_assert_store(p_store integer,p_write boolean default true)
returns void language plpgsql stable security definer set search_path = pg_catalog, pg_temp
as $$
begin
    if not exists(select 1 from public.stores where store_id=p_store) then raise exception 'Магазин не найден'; end if;
    if pg_has_role(session_user,'flower_admin','member') then return; end if;
    if p_write and pg_has_role(session_user,'flower_analyst','member') then raise exception 'Аналитику запрещено изменять данные'; end if;
    if not public.user_has_store_access(p_store) then raise exception 'Нет доступа к этому магазину'; end if;
end
$$;

-- Обновлённая проверка прав на изменение позиции и совпадения магазина заказа и товара.
create or replace function public.check_order_item_store()
returns trigger language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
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
-- Запрет общего вызова триггерной функции.
revoke all on function public.check_order_item_store() from public;

-- RLS магазинов: полный доступ администратора, чтение аналитика и ограничение сотрудников по месту работы.
alter table public.stores enable row level security;
create policy fs_stores_admin on public.stores for all to flower_admin using(true) with check(true);
create policy fs_stores_read on public.stores for select to flower_analyst using(true);
create policy fs_stores_staff on public.stores for select to flower_manager,flower_florist,flower_seller,flower_courier
    using(public.user_has_store_access(store_id));
-- RLS ассортимента: ограничение видимости товарных позиций по доступным магазинам.
alter table public.store_products enable row level security;
create policy fs_products_admin on public.store_products for all to flower_admin using(true) with check(true);
create policy fs_products_analyst on public.store_products for select to flower_analyst using(true);
create policy fs_products_staff on public.store_products for select to flower_manager,flower_florist,flower_seller
    using(public.user_has_store_access(store_id));
-- RLS клиентов: отдельные правила для администратора, аналитика и сотрудников.
alter table public.customers enable row level security;
create policy fs_customers_admin on public.customers for all to flower_admin using(true) with check(true);
create policy fs_customers_analyst on public.customers for select to flower_analyst using(true);
-- Вспомогательная проверка наличия хотя бы одного заказа клиента.
create function public.fs_customer_has_orders(p_customer integer)
returns table(found boolean) language sql stable security definer set search_path = pg_catalog, pg_temp
as $$ select true from public.orders where customer_id=p_customer limit 1 $$;

-- Чтение клиентов сотрудниками при наличии видимого заказа либо отсутствии заказов.
create policy fs_customers_staff_read on public.customers for select to flower_manager,flower_seller,flower_florist
    using(exists(select 1 from public.orders o where o.customer_id=customers.customer_id)
        or not exists(select 1 from public.fs_customer_has_orders(customers.customer_id)));

-- Правила добавления и изменения клиентов менеджером и продавцом.
create policy fs_customers_staff_insert on public.customers for insert to flower_manager,flower_seller with check(true);
create policy fs_customers_staff_update on public.customers for update to flower_manager,flower_seller
    using(exists(select 1 from public.orders o where o.customer_id=customers.customer_id)
        or not exists(select 1 from public.fs_customer_has_orders(customers.customer_id)))
    with check(exists(select 1 from public.orders o where o.customer_id=customers.customer_id)
        or not exists(select 1 from public.fs_customer_has_orders(customers.customer_id)));

-- Правила поступления партий и списания отходов в доступных магазинах.
create policy fs_inventory_manager_insert on public.inventory_batches for insert to flower_manager
    with check(public.user_has_store_access(store_id));
create policy fs_writeoff_staff_waste on public.material_writeoffs for insert to flower_manager,flower_florist
    with check(reason='waste' and order_item_id is null and assignment_id is null and exists(
        select 1 from public.inventory_batches b where b.batch_id=material_writeoffs.batch_id and public.user_has_store_access(b.store_id)));

-- Дополнительные привилегии на таблицы и последовательности для предусмотренных операций GUI.
grant select on public.cities to flower_manager,flower_florist,flower_seller,flower_courier;
grant select on public.stores to flower_florist;
grant select on public.customers to flower_florist;
grant select,insert,update on public.customers to flower_manager;
grant update on public.customers to flower_seller;
grant select on public.suppliers to flower_manager;
grant insert on public.inventory_batches,public.material_writeoffs to flower_manager;
grant usage,select on sequence public.inventory_batches_batch_id_seq,public.material_writeoffs_writeoff_id_seq to flower_manager;
grant usage,select on sequence public.material_writeoffs_writeoff_id_seq,public.purchase_requests_request_id_seq to flower_florist;
grant usage,select on sequence public.orders_order_id_seq,public.order_items_order_item_id_seq,public.customers_customer_id_seq to flower_manager,flower_seller;
grant usage,select on sequence public.purchase_requests_request_id_seq to flower_manager;
grant usage,select on all sequences in schema public to flower_admin;

-- Контроль работы сотрудника только в магазинах одного города.
create function public.fs_employee_city_guard()
returns trigger language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
begin
    -- Проверка при назначении сотрудника в магазин.
    if tg_table_name='employees_stores' then
        perform 1 from public.employees where employee_id=new.employee_id for update;
        if exists(select 1 from public.employees_stores es join public.stores s using(store_id)
            join public.stores target on target.store_id=new.store_id
            where es.employee_id=new.employee_id and s.city_id<>target.city_id
                and (tg_op='INSERT' or (es.employee_id,es.store_id)<>(old.employee_id,old.store_id))) then
            raise exception 'Сотрудник может работать в нескольких магазинах только одного города';
        end if;
    -- Проверка при изменении города магазина с назначенными сотрудниками.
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
-- Триггер проверки города при изменении мест работы сотрудника.
create trigger fs_employee_city before insert or update on public.employees_stores
    for each row execute function public.fs_employee_city_guard();
-- Триггер проверки города при изменении самого магазина.
create trigger fs_store_city before update of city_id on public.stores
    for each row execute function public.fs_employee_city_guard();

-- Проверка количества, статуса, автора и магазина заявки на закупку.
create function public.fs_purchase_guard()
returns trigger language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
begin
    perform public.fs_assert_store(new.store_id);
    if new.quantity<=0 or new.status not in('pending','approved','ordered','received','cancelled') then
        raise exception 'Проверьте количество и статус заявки';
    end if;
    if not exists(select 1 from public.employees_stores where employee_id=new.requested_by_employee_id and store_id=new.store_id) then
        raise exception 'Сотрудник не работает в выбранном магазине';
    end if;
    -- Проверка полномочий автора заявки и ограничение редактируемых полей.
    if tg_op='INSERT' and not pg_has_role(session_user,'flower_admin','member') and
        (new.requested_by_employee_id<>public.fs_current_employee() or
            not(pg_has_role(session_user,'flower_manager','member') or pg_has_role(session_user,'flower_florist','member'))) then
        raise exception 'Заявку можно оформлять только от своего имени';
    end if;
    if tg_op='UPDATE' and not pg_has_role(session_user,'flower_admin','member') and
        (new.store_id,new.material_id,new.requested_by_employee_id,new.quantity,new.request_date) is distinct from
        (old.store_id,old.material_id,old.requested_by_employee_id,old.quantity,old.request_date) then
        raise exception 'После создания заявки можно изменять только её статус и примечание';end if;
    -- Проверка начального статуса и допустимых переходов заявки.
    if tg_op='INSERT' and new.status<>'pending' then raise exception 'Новая заявка должна ожидать рассмотрения'; end if;
    if tg_op='UPDATE' and new.status<>old.status and not(
        old.status='pending' and new.status in('approved','cancelled') or
        old.status='approved' and new.status in('ordered','cancelled') or
        old.status='ordered' and new.status in('received','cancelled')) then raise exception 'Недопустимый переход статуса заявки'; end if;
    return new;
end
$$;
-- Запуск проверки заявки перед добавлением или изменением.
create trigger fs_purchase_validate before insert or update on public.purchase_requests
    for each row execute function public.fs_purchase_guard();

-- Проверка рабочего интервала, места работы и отсутствия пересекающихся смен.
create function public.fs_shift_guard()
returns trigger language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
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
-- Запуск проверки смены перед добавлением или изменением.
create trigger fs_shift_validate before insert or update on public.employee_shifts for each row execute function public.fs_shift_guard();

-- Изменение статуса заявки администратором или менеджером в пределах текущих прав.
create function public.fs_purchase_status(p_id integer,p_status text)
returns void language plpgsql security invoker set search_path = pg_catalog, pg_temp
as $$
begin
    if not(pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_manager','member')) then
        raise exception 'Нет права изменять статус заявки'; end if;
    update public.purchase_requests set status=p_status where request_id=p_id;
    if not found then raise exception 'Заявка недоступна'; end if;
end
$$;

-- Регистрация списания отходов после проверки роли, магазина, количества и примечания.
create function public.fs_writeoff_waste(p_batch integer,p_quantity numeric,p_notes text)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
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

-- Проверка количества, закупочной цены, дат партии и сохранности истории списаний.
create function public.fs_inventory_guard()
returns trigger language plpgsql security invoker set search_path = pg_catalog, pg_temp
as $$
begin
    if new.quantity<=0 or new.unit_cost<0 or new.received_date>current_date
        or new.expiration_date<new.received_date then raise exception 'Проверьте количество, закупочную цену и даты партии';end if;
    if tg_op='UPDATE' and (new.quantity,new.store_id,new.material_id) is distinct from(old.quantity,old.store_id,old.material_id)
        and exists(select 1 from public.material_writeoffs where batch_id=old.batch_id) then
        raise exception 'Партия имеет историю списаний. Исходное количество и принадлежность изменять нельзя';end if;
    return new;
end
$$;
-- Запуск проверки складской партии.
create trigger fs_inventory_validate before insert or update on public.inventory_batches
    for each row execute function public.fs_inventory_guard();

-- Проверка достаточности материалов на полный состав заказа с учётом срока годности и резервов других заказов.
create function public.fs_basket_ok(p_store integer,p_items jsonb,p_at timestamptz,p_exclude integer)
returns boolean language sql stable security definer set search_path = pg_catalog, pg_temp
as $$
    -- Разбор состава заказа из JSON и расчёт потребности по каждому материалу.
    with lines as(select * from jsonb_to_recordset(p_items) as x(store_product_id integer,quantity integer)),
    required as(
        select pm.material_id,sum(pm.quantity_required*x.quantity) as quantity
        from lines x join public.store_products sp using(store_product_id)
        join public.product_materials pm using(product_id) group by pm.material_id),
    -- Расчёт фактических остатков свежих партий за вычетом списаний.
    stock as(
        select b.material_id,sum(b.quantity-coalesce(w.used,0)) as quantity from public.inventory_batches b
        left join(select batch_id,sum(quantity) as used from public.material_writeoffs group by batch_id) w using(batch_id)
        where b.store_id=p_store and (b.expiration_date is null or b.expiration_date>=p_at::date) group by b.material_id),
    -- Расчёт материалов, необходимых другим новым и собираемым заказам.
    reserved as(
        select pm.material_id,sum(pm.quantity_required*i.quantity) as quantity
        from public.orders o join public.order_items i using(order_id)
        join public.store_products sp using(store_product_id) join public.product_materials pm using(product_id)
        where o.store_id=p_store and o.status in('new','assembling') and o.order_id<>p_exclude group by pm.material_id)
    -- Проверка допустимости позиций, отсутствия дублей и достаточности свободного остатка.
    select jsonb_array_length(p_items)>0 and
        not exists(select 1 from lines x where x.quantity is null or x.quantity<1 or x.quantity>1000 or
            not exists(select 1 from public.store_products sp where sp.store_product_id=x.store_product_id and sp.store_id=p_store)
            or not exists(select 1 from public.store_products sp join public.product_materials pm using(product_id)
                where sp.store_product_id=x.store_product_id)) and
        not exists(select 1 from lines group by store_product_id having count(*)>1) and
        exists(select 1 from required) and not exists(select 1 from required r left join stock s using(material_id)
            left join reserved v using(material_id) where r.quantity>coalesce(s.quantity,0)-coalesce(v.quantity,0))
$$;

-- Первоначальная версия подбора вариантов заказа; обновляется скриптом 003_order_fixes.sql.
create function public.fs_order_options(p_store integer,p_items jsonb,p_requested timestamptz,p_delivery boolean,p_exclude integer default 0)
returns table(store_id integer,store_name text,start_at timestamptz,end_at timestamptz,florist_id integer,courier_id integer,
    delivery_at timestamptz,available boolean,reason text,items jsonb)
language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
declare
    v_first integer; v_candidate record; v_slot record; v_courier record;
    v_duration integer; v_start timestamptz; v_seed timestamptz; v_alternatives integer[]; v_mapped jsonb;
begin
    -- Проверка магазина, состава заказа и допустимого количества товаров.
    perform public.fs_assert_store(p_store,false);
    if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then
        raise exception 'Добавьте от 1 до 100 позиций заказа'; end if;
    if exists(select 1 from jsonb_to_recordset(p_items) as x(store_product_id integer,quantity integer)
        left join public.store_products sp using(store_product_id)
        where sp.store_id is distinct from p_store or x.quantity is null or x.quantity not between 1 and 1000) then
        raise exception 'Состав заказа содержит недопустимое количество или товар другого магазина'; end if;
    -- Получение исходных подсказок по времени сборки и альтернативным магазинам.
    select (p_items->0->>'store_product_id')::integer into v_first;
    if pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_analyst','member') then
        select array_agg(a.alternative_store_id) into v_alternatives from public.suggest_alternative_stores(v_first) a;
        select a.available_start into v_seed from public.suggest_assembly_time(v_first,p_requested) a;
    else
        select array_agg(a.alternative_store_id) into v_alternatives from public.get_alternative_stores(v_first) a;
        select a.available_start into v_seed from public.get_assembly_time(v_first,p_requested) a;
    end if;
    -- Перебор подходящих магазинов исходного города.
    for v_candidate in select s.store_id,concat_ws(', ',c.city_name,s.address) as address from public.stores s
        join public.cities c using(city_id) where s.store_id=p_store or
            (s.store_id=any(coalesce(v_alternatives,array[]::integer[])) and s.city_id=(select city_id from public.stores where stores.store_id=p_store))
        order by (s.store_id=p_store) desc,s.store_id
    loop
        store_id=v_candidate.store_id; store_name=v_candidate.address;
        start_at=null;end_at=null;florist_id=null;courier_id=null;delivery_at=null;available=false;
        -- Сопоставление позиций заказа с ассортиментом выбранного магазина.
        select jsonb_agg(jsonb_build_object('store_product_id',target.store_product_id,'quantity',x.quantity)) into v_mapped
        from jsonb_to_recordset(p_items) as x(store_product_id integer,quantity integer)
        join public.store_products source on source.store_product_id=x.store_product_id
        left join public.store_products target on target.product_id=source.product_id and target.store_id=v_candidate.store_id;
        items=v_mapped;
        if exists(select 1 from jsonb_array_elements(v_mapped) x where x->>'store_product_id' is null) then
            reason='Не весь состав есть в ассортименте';return next;continue;end if;
        if not public.fs_basket_ok(v_candidate.store_id,v_mapped,greatest(p_requested,now()),p_exclude) then
            reason='Недостаточно свежих материалов на весь состав с учётом резервов';return next;continue;end if;
        -- Расчёт общей продолжительности сборки.
        select sum(p.assembly_time_minutes*x.quantity)::integer into v_duration
        from jsonb_to_recordset(v_mapped) as x(store_product_id integer,quantity integer)
        join public.store_products sp using(store_product_id) join public.products p using(product_id);
        reason='Нет свободного флориста или курьера в ближайшие 7 дней';
        -- Поиск свободного интервала флориста по рабочим сменам и назначениям.
        for v_slot in
            select sh.employee_id,slot.at as at from public.employee_shifts sh
            join public.employees e using(employee_id) join public.job_positions jp using(position_id)
            join public.employees_stores es on es.employee_id=sh.employee_id and es.store_id=sh.store_id
            cross join lateral generate_series(greatest(sh.shift_start,p_requested,now(),case when v_candidate.store_id=p_store and p_exclude=0 then v_seed else p_requested end),
                least(sh.shift_end-make_interval(mins=>v_duration),greatest(p_requested,now())+interval '7 days'),interval '15 minutes') as slot(at)
            where sh.store_id=v_candidate.store_id and sh.status='scheduled' and lower(jp.position_name)='флорист'
                and not exists(select 1 from public.order_assignments a where a.employee_id=sh.employee_id and a.order_id<>p_exclude
                    and a.status not in('completed','cancelled','canceled')
                    and coalesce(a.planned_start,a.started_at,a.assigned_at)<slot.at+make_interval(mins=>v_duration)
                    and coalesce(a.planned_end,'infinity'::timestamptz)>slot.at)
            order by slot.at,sh.employee_id limit 1000
        loop
            if not public.fs_basket_ok(v_candidate.store_id,v_mapped,v_slot.at,p_exclude) then continue;end if;
            v_start=v_slot.at;
            -- При необходимости поиск свободного курьера после окончания сборки.
            if p_delivery then
                select sh.employee_id,slot.at as at into v_courier from public.employee_shifts sh
                join public.employees e using(employee_id) join public.job_positions jp using(position_id)
                join public.employees_stores es on es.employee_id=sh.employee_id and es.store_id=sh.store_id
                cross join lateral generate_series(greatest(sh.shift_start,v_start+make_interval(mins=>v_duration)),
                    least(sh.shift_end-interval '30 minutes',v_start+interval '1 day'),interval '15 minutes') as slot(at)
                where sh.store_id=v_candidate.store_id and sh.status='scheduled' and lower(jp.position_name)='курьер'
                    and not exists(select 1 from public.delivery_assignments d where d.courier_employee_id=sh.employee_id
                        and d.order_id<>p_exclude and d.status not in('completed','cancelled','canceled')
                        and coalesce(d.scheduled_delivery_at,d.started_at,d.created_at)<slot.at+interval '30 minutes'
                        and case when d.started_at is not null and d.completed_at is null then 'infinity'::timestamptz
                            else coalesce(d.completed_at,d.scheduled_delivery_at+interval '30 minutes','infinity'::timestamptz) end>slot.at)
                order by slot.at,sh.employee_id limit 1;
                if not found then continue;end if;
                courier_id=v_courier.employee_id;delivery_at=v_courier.at;
            end if;
            -- Формирование результата для рассматриваемого магазина.
            start_at=v_start;end_at=v_start+make_interval(mins=>v_duration);florist_id=v_slot.employee_id;
            available=true;reason='Доступен весь состав заказа';exit;
        end loop;
        return next;
    end loop;
end
$$;

-- Подготовка редактирования нового заказа с проверкой версии строки и истории выполнения.
create function public.fs_prepare_order_edit(p_id integer,p_version text)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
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

-- Первоначальная функция назначения сборки и доставки; обновляется скриптом 003_order_fixes.sql.
create function public.fs_schedule_order(p_id integer,p_start timestamptz)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
declare v_order public.orders;v_items jsonb;v_option record;v_assignment integer;
begin
    if not(pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_manager','member')
        or pg_has_role(session_user,'flower_seller','member')) then raise exception 'Нет права оформлять заказ';end if;
    -- Блокировка заказа и проверка прав, статуса и возможности назначения.
    perform pg_advisory_xact_lock(73466201);
    select * into v_order from public.orders where order_id=p_id for update;
    if not found or v_order.status<>'new' then raise exception 'Нужен новый доступный заказ';end if;
    perform public.fs_assert_store(v_order.store_id);
    if pg_has_role(session_user,'flower_seller','member') and not pg_has_role(session_user,'flower_admin','member')
        and not pg_has_role(session_user,'flower_manager','member') and
        (select pg_xact_status(xmin::text::xid8) from public.orders where order_id=p_id) is distinct from 'in progress' then
        raise exception 'Продавец может назначать сборку только при создании нового заказа';end if;
    if exists(select 1 from public.order_assignments where order_id=p_id and started_at is not null) then
        raise exception 'Сборка заказа уже начата';end if;
    -- Повторная проверка состава и доступности выбранного времени.
    select jsonb_agg(jsonb_build_object('store_product_id',store_product_id,'quantity',quantity)) into v_items
        from public.order_items where order_id=p_id;
    if v_items is null then raise exception 'Нельзя сохранить пустой заказ';end if;
    select * into v_option from public.fs_order_options(v_order.store_id,v_items,p_start,v_order.order_type='delivery',p_id) f
        where f.store_id=v_order.store_id and f.available order by f.start_at limit 1;
    if not found or abs(extract(epoch from(v_option.start_at-p_start)))>60 then
        raise exception 'Материалы или выбранное время больше недоступны. Подберите новый вариант';end if;
    -- Создание либо обновление задания на сборку.
    select assignment_id into v_assignment from public.order_assignments where order_id=p_id and status<>'cancelled' order by assignment_id limit 1 for update;
    if found then
        update public.order_assignments set employee_id=v_option.florist_id,planned_start=v_option.start_at,planned_end=v_option.end_at where assignment_id=v_assignment;
    else
        insert into public.order_assignments(order_id,employee_id,assigned_at,status,planned_start,planned_end)
            values(p_id,v_option.florist_id,now(),'assigned',v_option.start_at,v_option.end_at);
    end if;
    -- Назначение доставки или отмена прежнего назначения для самовывоза.
    if v_order.order_type='delivery' then
        update public.delivery_assignments set courier_employee_id=v_option.courier_id,scheduled_delivery_at=v_option.delivery_at
            where order_id=p_id and status in('assigned','pending');
        if not found then insert into public.delivery_assignments(order_id,courier_employee_id,scheduled_delivery_at,created_at,status)
            values(p_id,v_option.courier_id,v_option.delivery_at,now(),'assigned');end if;
    else
        update public.delivery_assignments set status='cancelled' where order_id=p_id and status in('assigned','pending');
    end if;
end
$$;

-- Первоначальная функция назначения сборки по времени заказа.
create function public.fs_assign_order(p_id integer)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
declare v_at timestamptz;
begin
    if not(pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_manager','member')) then
        raise exception 'Нет права назначать сборку';end if;
    select greatest(coalesce(requested_time,now()),now()) into v_at from public.orders where order_id=p_id;
    perform public.fs_schedule_order(p_id,v_at);
end
$$;

-- Проверка типа, статуса, адреса и допустимости изменения заказа.
create function public.fs_order_guard()
returns trigger language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
begin
    if tg_op='UPDATE' and not(pg_has_role(session_user,'flower_admin','member')
        or pg_has_role(session_user,'flower_manager','member')
        or pg_has_role(session_user,'flower_florist','member')
        or pg_has_role(session_user,'flower_courier','member')) then
        raise exception 'Нет права изменять существующий заказ';end if;
    -- Проверка допустимых типов и статусов, обязательного адреса доставки и начального статуса.
    if new.order_type not in('pickup','delivery') or new.status not in('new','assembling','ready','delivering','delivered','cancelled') then
        raise exception 'Недопустимый тип или статус заказа';end if;
    if new.order_type='delivery' and (length(btrim(coalesce(new.delivery_address,'')))<8
        or new.delivery_address !~ '[0-9]' or new.delivery_address !~ '[[:alpha:]]') then raise exception 'Укажите полный адрес доставки';end if;
    if tg_op='INSERT' and new.status<>'new' then raise exception 'Новый заказ должен иметь начальный статус';end if;
    -- Контроль переходов между статусами и завершения связанных заданий.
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
    -- Защита реквизитов заказа после передачи в работу.
    if tg_op='UPDATE' and old.status<>'new' and (new.customer_id,new.store_id,new.order_type,new.requested_time,new.delivery_address,new.special_requests)
        is distinct from(old.customer_id,old.store_id,old.order_type,old.requested_time,old.delivery_address,old.special_requests) then
        raise exception 'Состав и реквизиты принятого в работу заказа изменять нельзя';end if;
    return new;
end
$$;
-- Запуск проверки перед созданием или изменением заказа.
create trigger fs_order_validate before insert or update on public.orders for each row execute function public.fs_order_guard();

-- Проверка прав, статуса заказа, количества и цены позиции; защита истории списаний.
create function public.fs_item_guard()
returns trigger language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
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
-- Запуск проверки перед добавлением, изменением или удалением позиции.
create trigger fs_item_validate before insert or update or delete on public.order_items for each row execute function public.fs_item_guard();

-- Первоначальная отложенная проверка непустого заказа и наличия материалов.
create function public.fs_order_not_empty()
returns trigger language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
declare v_id integer;v_order public.orders;v_items jsonb;
begin
    if tg_table_name='orders' then v_id=new.order_id;
    elsif tg_op='DELETE' then v_id=old.order_id;else v_id=new.order_id;end if;
    if exists(select 1 from public.orders where order_id=v_id and status<>'cancelled')
        and not exists(select 1 from public.order_items where order_id=v_id) then raise exception 'Нельзя сохранить пустой заказ';end if;
    select * into v_order from public.orders where order_id=v_id;
    if found and v_order.status in('new','assembling') then
        perform pg_advisory_xact_lock(73466201);
        select jsonb_agg(jsonb_build_object('store_product_id',store_product_id,'quantity',quantity))
            into v_items from public.order_items where order_id=v_id;
        if not public.fs_basket_ok(v_order.store_id,v_items,greatest(coalesce(v_order.requested_time,now()),now()),v_id) then
            raise exception 'Недостаточно свежих материалов для всего заказа с учётом резервов';end if;
    end if;
    return null;
end
$$;
-- Отложенная проверка при добавлении или изменении заказа.
create constraint trigger fs_order_nonempty after insert or update on public.orders deferrable initially deferred
    for each row execute function public.fs_order_not_empty();
-- Отложенная проверка при изменении состава заказа.
create constraint trigger fs_items_nonempty after insert or update or delete on public.order_items deferrable initially deferred
    for each row execute function public.fs_order_not_empty();

-- Изменение статуса заказа администратором или менеджером; отмена незавершённых назначений.
create function public.fs_order_status(p_id integer,p_status text)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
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

-- Первоначальный вариант удаления только пустого нового заказа; заменяется скриптом 003_order_fixes.sql.
create function public.fs_delete_order(p_id integer)
returns void language plpgsql security invoker set search_path = pg_catalog, pg_temp
as $$
declare v_status text;
begin
    if not(pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_manager','member')) then
        raise exception 'Нет права удалять заказ';end if;
    select status into v_status from public.orders where order_id=p_id for update;
    if not found then raise exception 'Заказ недоступен';end if;
    if v_status<>'new' or exists(select 1 from public.order_items where order_id=p_id) then
        raise exception 'Удаление доступно только для пустого нового заказа. Заказ с составом и историей можно отменить';end if;
    delete from public.orders where order_id=p_id;
end
$$;

-- Начало и завершение сборки назначенным флористом либо администратором.
create function public.fs_assembly_action(p_assignment integer,p_complete boolean)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
declare v_task public.order_assignments;v_order public.orders;v_line record;v_batch record;v_need numeric;v_take numeric;
begin
    if not(pg_has_role(session_user,'flower_admin','member') or pg_has_role(session_user,'flower_florist','member')) then
        raise exception 'Операция доступна назначенному флористу';end if;
    -- Блокировка операции и проверка принадлежности задания.
    perform pg_advisory_xact_lock(73466201);
    select * into v_task from public.order_assignments where assignment_id=p_assignment for update;
    if not found then raise exception 'Задание не найдено';end if;
    if not pg_has_role(session_user,'flower_admin','member') and v_task.employee_id is distinct from public.fs_current_employee() then
        raise exception 'Задание назначено другому флористу';end if;
    select * into v_order from public.orders where order_id=v_task.order_id for update;
    perform public.fs_assert_store(v_order.store_id);
    -- Начало сборки с обновлением статусов задания и заказа.
    if not p_complete then
        if v_task.status<>'assigned' or v_order.status not in('new','assembling') then raise exception 'Задание нельзя начать';end if;
        update public.order_assignments set status='in_progress',started_at=now() where assignment_id=p_assignment;
        update public.orders set status='assembling' where order_id=v_task.order_id;
        return;
    end if;
    -- Проверка состояния сборки и отсутствия повторного списания.
    if v_task.status<>'in_progress' or v_task.started_at is null or v_order.status<>'assembling' then
        raise exception 'Сначала начните сборку';end if;
    if exists(select 1 from public.material_writeoffs where assignment_id=p_assignment and reason='assembly') then
        raise exception 'Материалы задания уже списаны';end if;
    -- Расчёт потребности материалов по каждой позиции заказа.
    for v_line in select i.order_item_id,pm.material_id,pm.quantity_required*i.quantity as required
        from public.order_items i join public.store_products sp using(store_product_id)
        join public.product_materials pm using(product_id) where i.order_id=v_task.order_id order by i.order_item_id,pm.material_id
    loop
        v_need=v_line.required;
        -- Выбор непросроченных партий с приоритетом ближайшего срока годности.
        for v_batch in select b.batch_id,b.quantity-coalesce(w.used,0) as remaining from public.inventory_batches b
            left join(select batch_id,sum(quantity) as used from public.material_writeoffs group by batch_id) w using(batch_id)
            where b.store_id=v_order.store_id and b.material_id=v_line.material_id
                and (b.expiration_date is null or b.expiration_date>=current_date)
                and b.quantity-coalesce(w.used,0)>0 order by b.expiration_date nulls last,b.received_date,b.batch_id for update of b
        loop
            -- Списание доступного количества из выбранной партии до покрытия потребности.
            v_take=least(v_need,v_batch.remaining);
            insert into public.material_writeoffs(batch_id,order_item_id,assignment_id,quantity,reason,writeoff_at,notes)
                values(v_batch.batch_id,v_line.order_item_id,p_assignment,v_take,'assembly',now(),'Сборка заказа');
            v_need=v_need-v_take;if v_need<=0 then exit;end if;
        end loop;
        if v_need>0 then raise exception 'Недостаточно свежих материалов для завершения сборки';end if;
    end loop;
    -- Завершение задания и перевод заказа в готовый статус при завершении всех заданий.
    if not found then raise exception 'У заказа нет состава материалов';end if;
    update public.order_assignments set status='completed',completed_at=now() where assignment_id=p_assignment;
    if not exists(select 1 from public.order_assignments where order_id=v_task.order_id and status not in('completed','cancelled')) then
        update public.orders set status='ready' where order_id=v_task.order_id;end if;
end
$$;

-- Назначение доставки с проверкой времени, готовности и занятости курьеров.
create function public.fs_assign_delivery(p_id integer,p_at timestamptz)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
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
    -- Подбор курьера со свободным 30-минутным интервалом в рабочей смене.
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

-- Начало и завершение доставки с проверкой назначенного курьера.
create function public.fs_delivery_action(p_delivery integer,p_complete boolean)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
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
    -- Начало доставки только после сборки и фиксация её завершения.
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

-- Отзыв права общего вызова перечисленных функций.
revoke all on function public.fs_current_employee(),public.fs_employee_names(),public.fs_assert_store(integer,boolean),
    public.fs_customer_has_orders(integer),public.fs_employee_city_guard(),public.fs_purchase_guard(),public.fs_purchase_status(integer,text),
    public.fs_writeoff_waste(integer,numeric,text),public.fs_inventory_guard(),public.fs_shift_guard(),
    public.fs_basket_ok(integer,jsonb,timestamptz,integer),public.fs_order_options(integer,jsonb,timestamptz,boolean,integer),
    public.fs_prepare_order_edit(integer,text),public.fs_schedule_order(integer,timestamptz),public.fs_assign_order(integer),
    public.fs_order_guard(),public.fs_item_guard(),public.fs_order_not_empty(),public.fs_order_status(integer,text),public.fs_delete_order(integer),
    public.fs_assembly_action(integer,boolean),public.fs_assign_delivery(integer,timestamptz),public.fs_delivery_action(integer,boolean) from public;
-- Назначение прав вызова функций соответствующим прикладным ролям.
grant execute on function public.fs_current_employee(),public.fs_employee_names() to flower_admin,flower_analyst,flower_manager,flower_florist,flower_seller,flower_courier;
grant execute on function public.fs_customer_has_orders(integer) to flower_manager,flower_seller,flower_florist;
grant execute on function public.fs_purchase_status(integer,text) to flower_admin,flower_manager;
grant execute on function public.fs_writeoff_waste(integer,numeric,text) to flower_admin,flower_manager,flower_florist;
grant execute on function public.fs_order_options(integer,jsonb,timestamptz,boolean,integer) to flower_admin,flower_manager,flower_seller;
grant execute on function public.fs_prepare_order_edit(integer,text),public.fs_assign_order(integer),public.fs_order_status(integer,text),
    public.fs_delete_order(integer),public.fs_assign_delivery(integer,timestamptz) to flower_admin,flower_manager;
grant execute on function public.fs_schedule_order(integer,timestamptz) to flower_admin,flower_manager,flower_seller;
grant execute on function public.fs_assembly_action(integer,boolean) to flower_admin,flower_florist;
grant execute on function public.fs_delivery_action(integer,boolean) to flower_admin,flower_courier;

-- Фиксация установки функций, триггеров и привилегий.
commit;
