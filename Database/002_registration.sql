-- Установка функций регистрации и назначения ролей в одной транзакции.
begin;

-- Регистрация сотрудника: создание серверной учётной записи и связанных прикладных записей.
create function public.fs_register_user(p_employee integer,p_login text,p_password text,p_role text)
-- Функция выполняется с правами владельца; session_user используется для проверки вызывающего пользователя.
returns void language plpgsql security definer
set search_path = pg_catalog, pg_temp
set password_encryption = 'scram-sha-256'
as $$
declare v_user integer;v_role integer;
begin
    -- Проверка прав администратора, допустимой роли, формата логина и длины пароля.
    if not pg_has_role(session_user,'flower_admin','member') then raise exception 'Регистрация доступна только администратору';end if;
    if p_role not in('flower_admin','flower_analyst','flower_manager','flower_florist','flower_seller','flower_courier') then
        raise exception 'Недопустимая роль';end if;
    if p_login is null or p_login !~ '^u_[a-z][a-z0-9_]{2,55}$' then
        raise exception 'Логин должен начинаться с u_, содержать латинские строчные буквы, цифры и подчёркивания';end if;
    if p_password is null or length(p_password)<10 or length(p_password)>128 then raise exception 'Пароль должен содержать от 10 до 128 символов';end if;
    -- Транзакционная рекомендательная блокировка сериализует вызовы регистрации с тем же ключом.
    perform pg_advisory_xact_lock(73466202);
    -- Проверка существования сотрудника и наличия назначенного места работы.
    perform 1 from public.employees where employee_id=p_employee for update;
    if not found then raise exception 'Выберите существующего сотрудника';end if;
    if not exists(select 1 from public.employees_stores where employee_id=p_employee) then
        raise exception 'Сначала назначьте сотруднику место работы';end if;
    -- Проверка уникальности серверного логина и прикладной учётной записи сотрудника.
    if exists(select 1 from pg_roles where rolname=p_login) or exists(
        select 1 from public.app_users where 'u_' || replace(username,'.','_')=p_login or employee_id=p_employee) then
        raise exception 'Логин или учётная запись сотрудника уже существует';end if;
    -- Поиск соответствующей роли в справочнике приложения.
    select role_id into v_role from public.app_roles where role_name=substr(p_role,8);
    if v_role is null then raise exception 'Прикладная роль не найдена';end if;
    -- Создание обычного пользователя PostgreSQL с SCRAM-аутентификацией и назначение выбранной роли; format экранирует идентификаторы и литерал.
    execute format('create role %I login inherit nosuperuser nocreatedb nocreaterole noreplication nobypassrls password %L',p_login,p_password);
    execute format('grant %I to %I',p_role,p_login);
    -- Сохранение связи с сотрудником и прикладной ролью; в password_hash записывается служебная метка, а не пароль.
    insert into public.app_users(employee_id,username,password_hash,is_active,created_at)
        values(p_employee,substr(p_login,3),'postgresql:scram-sha-256',true,now()) returning user_id into v_user;
    insert into public.user_roles(user_id,role_id) values(v_user,v_role);
-- Обработка исключений без включения пароля в возвращаемое сообщение.
exception
    when raise_exception then raise;
    when others then raise exception 'Регистрация не выполнена. Проверьте уникальность логина и установку серверной функции';
end
$$;

-- Изменение роли существующего пользователя с синхронизацией серверной и прикладной записей.
create function public.fs_set_user_role(p_user integer,p_role text)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
declare v_login text;v_role integer;v_old text;
begin
    -- Проверка полномочий вызывающего пользователя и списка допустимых ролей.
    if not pg_has_role(session_user,'flower_admin','member') then raise exception 'Назначение ролей доступно только администратору';end if;
    if p_role not in('flower_admin','flower_analyst','flower_manager','flower_florist','flower_seller','flower_courier') then
        raise exception 'Недопустимая роль';end if;
    -- Получение активной учётной записи с блокировкой строки; изменение собственной роли запрещено.
    select 'u_' || replace(username,'.','_') into v_login from public.app_users where user_id=p_user and is_active for update;
    if not found or v_login=session_user or v_login !~ '^u_[a-z][a-z0-9_]{2,55}$' then
        raise exception 'Нельзя изменить роль этой учётной записи';end if;
    -- Проверка атрибутов серверной учётной записи и отсутствия сторонних групповых ролей.
    if not exists(select 1 from pg_roles where rolname=v_login and rolcanlogin and not rolsuper and not rolcreaterole and not rolbypassrls) then
        raise exception 'Учётная запись не является обычным пользователем приложения';end if;
    if exists(select 1 from pg_auth_members m join pg_roles r on r.oid=m.roleid join pg_roles u on u.oid=m.member
        where u.rolname=v_login and r.rolname not in('flower_admin','flower_analyst','flower_manager','flower_florist','flower_seller','flower_courier')) then
        raise exception 'Учётная запись имеет внешние роли и требует проверки владельцем БД';end if;
    -- Поиск новой прикладной роли.
    select role_id into v_role from public.app_roles where role_name=substr(p_role,8);
    if v_role is null then raise exception 'Прикладная роль не найдена';end if;
    -- Отзыв прежних прикладных групп PostgreSQL и назначение новой группы.
    for v_old in select r.rolname from pg_auth_members m join pg_roles r on r.oid=m.roleid join pg_roles u on u.oid=m.member
        where u.rolname=v_login and r.rolname in('flower_admin','flower_analyst','flower_manager','flower_florist','flower_seller','flower_courier')
    loop execute format('revoke %I from %I',v_old,v_login);end loop;
    execute format('grant %I to %I',p_role,v_login);
    -- Обновление связи пользователя с ролью в таблице user_roles.
    delete from public.user_roles where user_id=p_user;
    insert into public.user_roles(user_id,role_id) values(p_user,v_role);
end
$$;

-- Запрет общего доступа к функциям; право вызова предоставляется администраторам приложения.
revoke all on function public.fs_register_user(integer,text,text,text),public.fs_set_user_role(integer,text) from public;
grant execute on function public.fs_register_user(integer,text,text,text),public.fs_set_user_role(integer,text) to flower_admin;
-- Ограничение прямых изменений таблиц учётных записей и чтения парольного поля.
revoke insert,update,delete,truncate,references,trigger on public.app_users,public.user_roles,public.app_roles from flower_admin;
revoke select on public.app_users from flower_admin;
grant select(user_id,employee_id,username,is_active,created_at) on public.app_users to flower_admin;

-- Фиксация установки функций и привилегий.
commit;
