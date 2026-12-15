-- Создание исходной схемы базы данных в одной транзакции.
BEGIN;


-- Магазины сети: наименование, город, адрес, индекс и телефон.
CREATE TABLE IF NOT EXISTS public.stores
(
    store_id integer NOT NULL,
    store_name character varying(100) NOT NULL,
    city_id integer NOT NULL,
    postal_code character varying(20) NOT NULL,
    phone character varying(20) NOT NULL,
    address character varying(255) NOT NULL,
    PRIMARY KEY (store_id)
);

-- Сотрудники: ФИО, должность, контакты, зарплата, стаж и дата рождения.
CREATE TABLE IF NOT EXISTS public.employees
(
    employee_id integer NOT NULL,
    last_name character varying(100) NOT NULL,
	first_name character varying(100) NOT NULL,
	middle_name character varying(100),
    position_id integer NOT NULL,
    phone character varying(20) NOT NULL,
    email character varying(150),
    salary numeric(12, 2) NOT NULL,
    experience_years integer NOT NULL,
    birth_date date NOT NULL,
    notes text,
    PRIMARY KEY (employee_id)
);

-- Связь многие ко многим между сотрудниками и магазинами; пара идентификаторов уникальна.
CREATE TABLE IF NOT EXISTS public.employees_stores
(
    employee_id integer NOT NULL,
    store_id integer NOT NULL,
    PRIMARY KEY (employee_id, store_id)
);

-- Поставщики цветов и материалов и контактные данные их представителей.
CREATE TABLE IF NOT EXISTS public.suppliers
(
    supplier_id integer NOT NULL,
    supplier_name character varying(150) NOT NULL,
    contact_last_name character varying(100),
	contact_first_name character varying(100),
	contact_middle_name character varying(100),
    phone character varying(20) NOT NULL,
    email character varying(150),
    address character varying(255),
    notes text,
    PRIMARY KEY (supplier_id)
);

-- Справочник материалов с категорией и единицей измерения.
CREATE TABLE IF NOT EXISTS public.materials
(
    material_id integer NOT NULL,
    material_name character varying(150) NOT NULL,
    category character varying(50) NOT NULL,
    measurement_unit character varying(20) NOT NULL,
    notes text,
    PRIMARY KEY (material_id)
);

-- Складские партии: магазин, материал, поставщик, исходное количество, даты и закупочная цена.
CREATE TABLE IF NOT EXISTS public.inventory_batches
(
    batch_id integer NOT NULL,
    store_id integer NOT NULL,
    material_id integer NOT NULL,
    supplier_id integer NOT NULL,
    quantity numeric(12, 2) NOT NULL,
    received_date date NOT NULL,
    expiration_date date,
    unit_cost numeric(12, 2) NOT NULL,
    PRIMARY KEY (batch_id)
);

-- Справочник букетов и композиций с категорией и временем сборки.
CREATE TABLE IF NOT EXISTS public.products
(
    product_id integer NOT NULL,
    product_name character varying(150) NOT NULL,
    category character varying(100) NOT NULL,
    assembly_time_minutes integer NOT NULL,
    notes text,
    PRIMARY KEY (product_id)
);

-- Ассортимент конкретного магазина и цена каждой товарной позиции.
CREATE TABLE IF NOT EXISTS public.store_products
(
    store_product_id integer NOT NULL,
    store_id integer NOT NULL,
    product_id integer NOT NULL,
    price numeric(12, 2) NOT NULL,
    PRIMARY KEY (store_product_id)
);

-- Рецептура товара: необходимое количество каждого материала на одну единицу продукции.
CREATE TABLE IF NOT EXISTS public.product_materials
(
    product_id integer NOT NULL,
    material_id integer NOT NULL,
    quantity_required numeric(12, 2) NOT NULL,
    PRIMARY KEY (product_id, material_id)
);

-- Клиенты сети и их контактные данные.
CREATE TABLE IF NOT EXISTS public.customers
(
    customer_id integer NOT NULL,
    last_name character varying(100) NOT NULL,
	first_name character varying(100) NOT NULL,
	middle_name character varying(100),
    phone character varying(20) NOT NULL,
    email character varying(150),
    notes text,
    PRIMARY KEY (customer_id)
);

-- Заказы: магазин, клиент, способ получения, даты, статус и пожелания.
CREATE TABLE IF NOT EXISTS public.orders
(
    order_id integer NOT NULL,
    customer_id integer,
    store_id integer NOT NULL,
    order_type character varying(20) NOT NULL,
    order_date timestamp with time zone NOT NULL,
    requested_time timestamp with time zone,
    delivery_address character varying(255),
    status character varying(30) NOT NULL,
    special_requests text,
    PRIMARY KEY (order_id)
);

-- Позиции заказа: товар магазина, количество и цена на момент оформления.
CREATE TABLE IF NOT EXISTS public.order_items
(
    order_item_id integer NOT NULL,
    order_id integer NOT NULL,
    store_product_id integer NOT NULL,
    quantity integer NOT NULL,
    unit_price numeric(12, 2) NOT NULL,
    PRIMARY KEY (order_item_id)
);

-- Прикладные учётные записи сотрудников; поле password_hash предназначено для парольного значения.
CREATE TABLE IF NOT EXISTS public.app_users
(
    user_id integer NOT NULL,
    employee_id integer NOT NULL,
    username character varying(100) NOT NULL,
    password_hash text NOT NULL,
    is_active boolean NOT NULL,
    created_at timestamp with time zone NOT NULL,
    PRIMARY KEY (user_id)
);

-- Справочник прикладных ролей.
CREATE TABLE IF NOT EXISTS public.app_roles
(
    role_id integer NOT NULL,
    role_name character varying(50) NOT NULL,
    description text,
    PRIMARY KEY (role_id)
);

-- Связь пользователей с прикладными ролями.
CREATE TABLE IF NOT EXISTS public.user_roles
(
    user_id integer NOT NULL,
    role_id integer NOT NULL,
    PRIMARY KEY (user_id, role_id)
);

-- Заявки сотрудников на закупку материалов для конкретного магазина.
CREATE TABLE IF NOT EXISTS public.purchase_requests
(
    request_id integer NOT NULL,
    store_id integer NOT NULL,
    material_id integer NOT NULL,
    requested_by_employee_id integer NOT NULL,
    quantity numeric(12, 2) NOT NULL,
    request_date timestamp with time zone NOT NULL,
    status character varying(30) NOT NULL,
    notes text,
    PRIMARY KEY (request_id)
);

-- Назначения флористов на сборку с плановым и фактическим временем.
CREATE TABLE IF NOT EXISTS public.order_assignments
(
    assignment_id integer NOT NULL,
    order_id integer NOT NULL,
    employee_id integer NOT NULL,
    assigned_at timestamp with time zone NOT NULL,
    started_at timestamp with time zone,
    completed_at timestamp with time zone,
    status character varying(30) NOT NULL,
    planned_start timestamp with time zone,
    planned_end timestamp with time zone,
    PRIMARY KEY (assignment_id)
);

-- Оценки и отзывы клиентов, связанные с заказами.
CREATE TABLE IF NOT EXISTS public.customer_feedback
(
    feedback_id integer NOT NULL,
    order_id integer NOT NULL,
    rating smallint NOT NULL,
    comment text,
    created_at timestamp with time zone NOT NULL,
    PRIMARY KEY (feedback_id)
);

-- Назначения курьеров и плановое и фактическое время доставки.
CREATE TABLE IF NOT EXISTS public.delivery_assignments
(
    delivery_id integer NOT NULL,
    order_id integer NOT NULL,
    courier_employee_id integer,
    scheduled_delivery_at timestamp with time zone,
    created_at timestamp with time zone NOT NULL,
    started_at timestamp with time zone,
    completed_at timestamp with time zone,
    status character varying(30) NOT NULL,
    PRIMARY KEY (delivery_id)
);

-- Рабочие смены сотрудников в магазинах.
CREATE TABLE IF NOT EXISTS public.employee_shifts
(
    shift_id integer NOT NULL,
    employee_id integer NOT NULL,
    store_id integer NOT NULL,
    shift_start timestamp with time zone NOT NULL,
    shift_end timestamp with time zone NOT NULL,
    status character varying(20) NOT NULL,
    notes text,
    PRIMARY KEY (shift_id)
);


-- Справочник должностей, отделённый от прикладных ролей доступа.
CREATE TABLE IF NOT EXISTS public.job_positions
(
    position_id integer NOT NULL,
    position_name character varying(100) NOT NULL,
    default_salary numeric(12,2) NOT NULL,
    description text,
    PRIMARY KEY (position_id)
);


-- Списания складских партий с необязательной привязкой к позиции заказа и заданию.
CREATE TABLE IF NOT EXISTS public.material_writeoffs
(
    writeoff_id integer NOT NULL,
    batch_id integer NOT NULL,
    order_item_id integer,
    assignment_id integer,
    quantity numeric(12,2) NOT NULL,
    reason character varying(20) NOT NULL,
    writeoff_at timestamp with time zone NOT NULL,
    notes text,
    PRIMARY KEY (writeoff_id)
);


-- Справочник городов для привязки магазинов.
CREATE TABLE IF NOT EXISTS public.cities
(
    city_id integer NOT NULL,
    city_name character varying(100) NOT NULL,
    PRIMARY KEY (city_id)
);


-- Внешние ключи обеспечивают связи между таблицами. NOT VALID откладывает проверку ранее существовавших строк, но не новых записей.
ALTER TABLE IF EXISTS public.employees_stores
    ADD FOREIGN KEY (employee_id)
    REFERENCES public.employees (employee_id)
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.employees_stores
    ADD FOREIGN KEY (store_id)
    REFERENCES public.stores (store_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.inventory_batches
    ADD FOREIGN KEY (store_id)
    REFERENCES public.stores (store_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.inventory_batches
    ADD FOREIGN KEY (material_id)
    REFERENCES public.materials (material_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.inventory_batches
    ADD FOREIGN KEY (supplier_id)
    REFERENCES public.suppliers (supplier_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.store_products
    ADD FOREIGN KEY (store_id)
    REFERENCES public.stores (store_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.store_products
    ADD FOREIGN KEY (product_id)
    REFERENCES public.products (product_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.product_materials
    ADD FOREIGN KEY (product_id)
    REFERENCES public.products (product_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.product_materials
    ADD FOREIGN KEY (material_id)
    REFERENCES public.materials (material_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.orders
    ADD FOREIGN KEY (customer_id)
    REFERENCES public.customers (customer_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.orders
    ADD FOREIGN KEY (store_id)
    REFERENCES public.stores (store_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.order_items
    ADD FOREIGN KEY (order_id)
    REFERENCES public.orders (order_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.order_items
    ADD FOREIGN KEY (store_product_id)
    REFERENCES public.store_products (store_product_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.app_users
    ADD FOREIGN KEY (employee_id)
    REFERENCES public.employees (employee_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.user_roles
    ADD FOREIGN KEY (user_id)
    REFERENCES public.app_users (user_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.user_roles
    ADD FOREIGN KEY (role_id)
    REFERENCES public.app_roles (role_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.purchase_requests
    ADD FOREIGN KEY (store_id)
    REFERENCES public.stores (store_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.purchase_requests
    ADD FOREIGN KEY (material_id)
    REFERENCES public.materials (material_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.purchase_requests
    ADD FOREIGN KEY (requested_by_employee_id)
    REFERENCES public.employees (employee_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.order_assignments
    ADD FOREIGN KEY (order_id)
    REFERENCES public.orders (order_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.order_assignments
    ADD FOREIGN KEY (employee_id)
    REFERENCES public.employees (employee_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.customer_feedback
    ADD FOREIGN KEY (order_id)
    REFERENCES public.orders (order_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.delivery_assignments
    ADD FOREIGN KEY (order_id)
    REFERENCES public.orders (order_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.delivery_assignments
    ADD FOREIGN KEY (courier_employee_id)
    REFERENCES public.employees (employee_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.employee_shifts
    ADD FOREIGN KEY (employee_id)
    REFERENCES public.employees (employee_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


ALTER TABLE IF EXISTS public.employee_shifts
    ADD FOREIGN KEY (store_id)
    REFERENCES public.stores (store_id) MATCH SIMPLE
    ON UPDATE NO ACTION
    ON DELETE NO ACTION
    NOT VALID;


-- Именованные внешние ключи для списаний, должностей и городов.
ALTER TABLE public.material_writeoffs
	ADD CONSTRAINT fk_writeoffs_batch
	FOREIGN KEY (batch_id)
	REFERENCES public.inventory_batches(batch_id);


ALTER TABLE public.material_writeoffs
	ADD CONSTRAINT fk_writeoffs_order_item
	FOREIGN KEY (order_item_id)
	REFERENCES public.order_items(order_item_id);


ALTER TABLE public.employees
	ADD CONSTRAINT fk_employees_position
	FOREIGN KEY (position_id)
	REFERENCES public.job_positions(position_id);


ALTER TABLE public.material_writeoffs
	ADD CONSTRAINT fk_writeoffs_assignment
	FOREIGN KEY (assignment_id)
	REFERENCES public.order_assignments(assignment_id);


ALTER TABLE public.stores
	ADD CONSTRAINT fk_stores_city
	FOREIGN KEY (city_id)
	REFERENCES public.cities(city_id);


-- Автоматическая генерация числовых идентификаторов средствами identity.
ALTER TABLE public.stores
ALTER COLUMN store_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.employees
ALTER COLUMN employee_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.suppliers
ALTER COLUMN supplier_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.materials
ALTER COLUMN material_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.inventory_batches
ALTER COLUMN batch_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.products
ALTER COLUMN product_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.store_products
ALTER COLUMN store_product_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.customers
ALTER COLUMN customer_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.orders
ALTER COLUMN order_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.order_items
ALTER COLUMN order_item_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.app_users
ALTER COLUMN user_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.app_roles
ALTER COLUMN role_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.purchase_requests
ALTER COLUMN request_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.order_assignments
ALTER COLUMN assignment_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.customer_feedback
ALTER COLUMN feedback_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.delivery_assignments
ALTER COLUMN delivery_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.employee_shifts
ALTER COLUMN shift_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.cities
ALTER COLUMN city_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.job_positions 
ALTER COLUMN position_id ADD GENERATED BY DEFAULT AS IDENTITY;

ALTER TABLE public.material_writeoffs
ALTER COLUMN writeoff_id ADD GENERATED BY DEFAULT AS IDENTITY;


-- Количество списания должно быть положительным.
ALTER TABLE public.material_writeoffs
ADD CONSTRAINT chk_writeoffs_quantity
CHECK (quantity > 0);

-- Допустимые причины списания: сборка заказа и отходы.
ALTER TABLE public.material_writeoffs
ADD CONSTRAINT chk_writeoffs_reason
CHECK (reason IN ('assembly', 'waste'));

-- При списании на сборку требуется ссылка на позицию заказа.
ALTER TABLE public.material_writeoffs
ADD CONSTRAINT chk_writeoffs_assembly
CHECK (
    reason <> 'assembly'
    OR order_item_id IS NOT NULL
);

-- Количество поступившего материала в партии должно быть положительным.
ALTER TABLE public.inventory_batches
ADD CONSTRAINT chk_batches_quantity
CHECK (quantity > 0);


-- Один товар магазина может встречаться в заказе только один раз.
ALTER TABLE public.order_items
    ADD CONSTRAINT uq_order_items_order_product
    UNIQUE (order_id, store_product_id);


-- Один вид товара может быть включён в ассортимент магазина только один раз.
ALTER TABLE public.store_products
    ADD CONSTRAINT uq_store_products_store_product
    UNIQUE (store_id, product_id);


-- Проверка соответствия магазина заказа магазину товарной позиции.
CREATE OR REPLACE FUNCTION public.check_order_item_store()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_store integer;
    v_product_store integer;
BEGIN
    -- Получение магазинов и блокировка связанных строк на время проверки.
    SELECT o.store_id, sp.store_id
    INTO v_order_store, v_product_store
    FROM public.orders o
    JOIN public.store_products sp
        ON sp.store_product_id = NEW.store_product_id
    WHERE o.order_id = NEW.order_id
    FOR SHARE OF o, sp;

    -- Отклонение отсутствующих записей или товаров другого магазина.
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Заказ или позиция ассортимента не найдены';
    END IF;

    IF v_order_store <> v_product_store THEN
        RAISE EXCEPTION
            'Товар принадлежит магазину %, а заказ оформлен в магазине %',
            v_product_store, v_order_store;
    END IF;

    RETURN NEW;
END;
$$;

-- Запуск проверки при добавлении позиции или изменении её связей.
CREATE TRIGGER trg_check_order_item_store
BEFORE INSERT OR UPDATE OF order_id, store_product_id
ON public.order_items
FOR EACH ROW
EXECUTE FUNCTION public.check_order_item_store();


-- Запрет изменения магазина заказа или товарной позиции при наличии связанных позиций заказа.
CREATE OR REPLACE FUNCTION public.prevent_store_change_with_items()
RETURNS trigger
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

-- Проверка перед сменой магазина существующего заказа.
CREATE TRIGGER trg_protect_order_store
BEFORE UPDATE OF store_id ON public.orders
FOR EACH ROW
EXECUTE FUNCTION public.prevent_store_change_with_items();

-- Проверка перед сменой магазина товара из ассортимента.
CREATE TRIGGER trg_protect_product_store
BEFORE UPDATE OF store_id ON public.store_products
FOR EACH ROW
EXECUTE FUNCTION public.prevent_store_change_with_items();


-- Проверка связей списания и достаточности остатка складской партии.
CREATE OR REPLACE FUNCTION public.validate_material_writeoff()
RETURNS trigger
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

    -- Блокировка партии на время проверки количества материала.
    SELECT store_id, quantity
    INTO v_batch_store, v_batch_quantity
    FROM public.inventory_batches
    WHERE batch_id = NEW.batch_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Складская партия не найдена';
    END IF;

    -- При наличии позиции заказа проверяется совпадение магазина с магазином партии.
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

    -- При наличии задания проверяются его магазин и соответствие заказу.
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

    -- Подсчёт уже списанного количества без повторного учёта изменяемой записи.
    SELECT COALESCE(SUM(quantity), 0)
    INTO v_used_quantity
    FROM public.material_writeoffs
    WHERE batch_id = NEW.batch_id
      AND (
          TG_OP = 'INSERT'
          OR writeoff_id <> NEW.writeoff_id
      );

    -- Отклонение списания, превышающего исходное количество партии.
    IF v_used_quantity + NEW.quantity > v_batch_quantity THEN
        RAISE EXCEPTION
            'Недостаточно материала в партии %. Доступно: %',
            NEW.batch_id,
            v_batch_quantity - v_used_quantity;
    END IF;

    RETURN NEW;
END;
$$;

-- Запуск проверки перед добавлением или изменением списания.
CREATE TRIGGER trg_validate_material_writeoff
BEFORE INSERT OR UPDATE
ON public.material_writeoffs
FOR EACH ROW
EXECUTE FUNCTION public.validate_material_writeoff();


-- Завершение транзакции создания исходной схемы.
END;