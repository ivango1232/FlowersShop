using System.Data;
using Npgsql;

namespace FlowersShop;

public partial class MainForm
{
    private void Run(Action action)
    {
        try { action(); }
        catch (Exception ex) { Ui.Error(this, ex); }
    }

    private bool IsAdmin => role == "Администратор";
    private bool Manages => IsAdmin || role == "Менеджер";

    private List<Choice> Stores() => Ui.Choices(connection, """
        select s.store_id, concat_ws(', ', c.city_name, s.address)
        from public.stores s join public.cities c using(city_id)
        where pg_has_role(session_user, 'flower_admin', 'member')
            or pg_has_role(session_user, 'flower_analyst', 'member')
            or public.user_has_store_access(s.store_id)
        order by c.city_name, s.address
        """);

    private List<Choice> Materials() => Ui.Choices(connection,
        "select material_id, material_name || ' (' || measurement_unit || ')' from public.materials order by material_name");

    private List<Choice> Employees(bool selfOnly = false) => Ui.Choices(connection, """
        select employee_id, full_name from public.fs_employee_names()
        where not @self or employee_id = public.fs_current_employee()
        order by full_name
        """, ("self", selfOnly));

    private DataGridView TablePage(string title, DataTable table, Action refresh,
        params (string Text, Action<DataGridView> Action, bool Visible)[] buttons)
    {
        ClearContent();
        DataGridView grid = Ui.Grid(table);
        FlowLayoutPanel actions = new() { Dock = DockStyle.Fill, AutoSize = true, WrapContents = true };
        foreach (var button in buttons)
            if (button.Visible) actions.Controls.Add(Ui.Button(button.Text, () => Run(() => button.Action(grid))));
        actions.Controls.Add(Ui.Button("Обновить", () => Run(refresh)));
        TableLayoutPanel layout = new() { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3 };
        layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        layout.Controls.Add(new Label { Text = title, AutoSize = true, Font = new Font("Segoe UI", 22F, FontStyle.Bold), ForeColor = green, Margin = new Padding(4, 4, 4, 14) });
        layout.Controls.Add(actions, 0, 1);
        layout.Controls.Add(grid, 0, 2);
        content.Controls.Add(layout);
        return grid;
    }

    private void ShowStock()
    {
        DataTable table = Db.Query(connection, """
            select b.batch_id as "Партия", b.store_id as "_store", b.material_id as "_material",
                concat_ws(', ', c.city_name, s.address) as "Магазин", m.material_name as "Материал",
                m.measurement_unit as "Ед. изм.", b.quantity as "Поступило",
                coalesce(w.used,0) as "Списано", b.quantity-coalesce(w.used,0) as "Остаток",
                b.received_date as "Дата поступления", b.expiration_date as "Срок годности", b.unit_cost as "Закупочная цена",
                case when b.expiration_date < current_date then 'Просрочено'
                    when b.expiration_date <= current_date+3 then 'Истекает срок' else 'В норме' end as "Свежесть"
            from public.inventory_batches b
            join public.stores s using(store_id) join public.cities c using(city_id)
            join public.materials m using(material_id)
            left join (select batch_id, sum(quantity) as used from public.material_writeoffs group by batch_id) w using(batch_id)
            order by c.city_name,s.address,m.material_name,b.expiration_date nulls last,b.batch_id
            """);
        TablePage("Склад", table, ShowStock,
            ("Поступление", _ => ReceiveBatch(), Manages),
            ("Списать", grid => Writeoff(Ui.Selected(grid)), Manages || role == "Флорист"),
            ("Заявка на закупку", grid => PurchaseDialog(Ui.Selected(grid)), Manages || role == "Флорист"));
    }

    private void ReceiveBatch()
    {
        using EditDialog dialog = new("Поступление материалов");
        ComboBox store = dialog.Select("Магазин", Stores());
        ComboBox material = dialog.Select("Материал", Materials());
        ComboBox supplier = dialog.Select("Поставщик", Ui.Choices(connection,
            "select supplier_id,supplier_name from public.suppliers order by supplier_name"));
        NumericUpDown quantity = dialog.Number("Количество", 1, 0.01m);
        NumericUpDown cost = dialog.Number("Закупочная цена за единицу");
        DateTimePicker received = dialog.Date("Дата поступления");
        DateTimePicker expires = dialog.Date("Срок годности", null, true);
        dialog.Save(() =>
        {
            if (received.Value.Date > DateTime.Today || expires.Checked && expires.Value.Date < received.Value.Date)
                throw new InvalidOperationException("Проверьте дату поступления и срок годности.");
            Db.Execute(connection, """
                insert into public.inventory_batches(store_id,material_id,supplier_id,quantity,received_date,expiration_date,unit_cost)
                values(@store,@material,@supplier,@quantity,@received::date,@expires::date,@cost)
                """, null, ("store", Ui.Id(store)), ("material", Ui.Id(material)), ("supplier", Ui.Id(supplier)),
                ("quantity", quantity.Value), ("received", received.Value.Date),
                ("expires", expires.Checked ? expires.Value.Date : null), ("cost", cost.Value));
        });
        if (dialog.ShowDialog(this) == DialogResult.OK) ShowStock();
    }

    private void Writeoff(DataRow row)
    {
        decimal remaining = Convert.ToDecimal(row["Остаток"]);
        if (remaining <= 0) throw new InvalidOperationException("В выбранной партии нет остатка.");
        using EditDialog dialog = new("Списание материалов");
        dialog.Field("Партия", new Label { Text = row["Материал"] + " — " + row["Магазин"], AutoSize = true });
        NumericUpDown quantity = dialog.Number("Количество", Math.Min(1, remaining), 0.01m, remaining);
        TextBox notes = dialog.TextField("Причина списания", "", 1000);
        dialog.Save(() => Db.Scalar(connection, """
            select public.fs_writeoff_waste(@batch,@quantity,@notes)
            """, null, ("batch", Convert.ToInt32(row["Партия"])), ("quantity", quantity.Value),
            ("notes", Ui.Required(notes, "Причина списания"))));
        if (dialog.ShowDialog(this) == DialogResult.OK) ShowStock();
    }

    private void ShowPurchases()
    {
        DataTable table = Db.Query(connection, """
            select pr.request_id as "Номер", concat_ws(', ',c.city_name,s.address) as "Магазин",
                m.material_name as "Материал", pr.quantity as "Количество", e.full_name as "Оформил",
                pr.request_date as "Дата", pr.status as "_status",
                case pr.status when 'pending' then 'Ожидает' when 'approved' then 'Одобрена'
                    when 'ordered' then 'Заказана' when 'received' then 'Получена' when 'cancelled' then 'Отменена' else pr.status end as "Статус",
                pr.notes as "Примечание"
            from public.purchase_requests pr join public.stores s using(store_id) join public.cities c using(city_id)
            join public.materials m using(material_id)
            left join public.fs_employee_names() e on e.employee_id=pr.requested_by_employee_id
            order by pr.request_date desc,pr.request_id desc
            """);
        TablePage("Заявки на закупку", table, ShowPurchases,
            ("Создать заявку", _ => PurchaseDialog(), Manages || role == "Флорист"),
            ("Изменить статус", grid => PurchaseStatus(Ui.Selected(grid)), Manages));
    }

    private void PurchaseDialog(DataRow? batch = null)
    {
        using EditDialog dialog = new("Заявка на закупку");
        ComboBox store = dialog.Select("Магазин", Stores(), batch is null ? null : Convert.ToInt32(batch["_store"]));
        ComboBox material = dialog.Select("Материал", Materials(), batch is null ? null : Convert.ToInt32(batch["_material"]));
        NumericUpDown quantity = dialog.Number("Количество", 1, 0.01m);
        ComboBox employee = dialog.Select("Оформил сотрудник", Employees(!IsAdmin));
        TextBox notes = dialog.TextField("Примечание", "", 1000);
        dialog.Save(() => Db.Execute(connection, """
            insert into public.purchase_requests(store_id,material_id,requested_by_employee_id,quantity,request_date,status,notes)
            values(@store,@material,@employee,@quantity,now(),'pending',@notes)
            """, null, ("store", Ui.Id(store)), ("material", Ui.Id(material)), ("employee", Ui.Id(employee)),
            ("quantity", quantity.Value), ("notes", Ui.Optional(notes))));
        if (dialog.ShowDialog(this) == DialogResult.OK) ShowPurchases();
    }

    private void PurchaseStatus(DataRow row)
    {
        using EditDialog dialog = new("Статус заявки");
        ComboBox status = dialog.Select("Новый статус", [new(0,"Одобрена"),new(1,"Заказана"),new(2,"Получена"),new(3,"Отменена")]);
        string[] codes = ["approved","ordered","received","cancelled"];
        dialog.Field("Учёт склада", new Label { AutoSize = true, Text = "Статус заявки не меняет остатки.\nФактическое поступление оформляется на складе." });
        dialog.Save(() => Db.Scalar(connection, "select public.fs_purchase_status(@id,@status)", null,
            ("id", Convert.ToInt32(row["Номер"])), ("status", codes[Ui.Id(status)])));
        if (dialog.ShowDialog(this) == DialogResult.OK) ShowPurchases();
    }

    private void ShowOrders(string section)
    {
        DataTable table = Db.Query(connection, """
            select o.order_id as "Номер", concat_ws(', ', c.city_name,s.address) as "Магазин",
                concat_ws(' ',cu.last_name,cu.first_name,cu.middle_name) as "Клиент",
                o.status as "_status", case o.status when 'new' then 'Новый' when 'assembling' then 'Собирается'
                    when 'ready' then 'Готов' when 'delivering' then 'Доставляется' when 'delivered' then 'Завершён'
                    when 'cancelled' then 'Отменён' else o.status end as "Статус",
                case o.order_type when 'pickup' then 'Самовывоз' else 'Доставка' end as "Получение",
                o.order_date as "Создан",o.requested_time as "Желаемое время",o.delivery_address as "Адрес доставки",
                (select coalesce(sum(i.quantity*i.unit_price),0) from public.order_items i where i.order_id=o.order_id) as "Стоимость, руб."
            from public.orders o join public.stores s using(store_id) join public.cities c using(city_id)
            left join public.customers cu using(customer_id)
            order by o.order_date desc,o.order_id desc
            """);
        TablePage(section, table, () => ShowOrders(section),
            ("Состав заказа", grid => OrderDetails(Convert.ToInt32(Ui.Selected(grid)["Номер"])), true),
            ("Добавить заказ", _ => OpenOrder(null), Manages || role == "Продавец"),
            ("Редактировать", grid => OpenOrder(Convert.ToInt32(Ui.Selected(grid)["Номер"])), Manages),
            ("Статус", grid => OrderStatus(Ui.Selected(grid)), Manages),
            ("Удалить", grid => DeleteOrder(Ui.Selected(grid)), Manages),
            ("Назначить сборку", grid => AssignFlorist(Convert.ToInt32(Ui.Selected(grid)["Номер"])), Manages));
    }

    private void OpenOrder(int? id)
    {
        using OrderForm dialog = new(connection, id);
        if (dialog.ShowDialog(this) == DialogResult.OK) ShowOrders("Заказы");
    }

    private void OrderDetails(int id)
    {
        DataTable table = Db.Query(connection, """
            select p.product_name as "Букет",i.quantity as "Количество",i.unit_price as "Цена, руб.",
                i.quantity*i.unit_price as "Сумма, руб."
            from public.order_items i join public.store_products sp using(store_product_id)
            join public.products p using(product_id) where i.order_id=@id order by i.order_item_id
            """, ("id", id));
        using Form dialog = new() { Text = $"FlowersShop — Состав заказа №{id}", StartPosition = FormStartPosition.CenterParent,
            ClientSize = new Size(850, 430), MinimumSize = new Size(500,300), Font = Font, AutoScaleMode = AutoScaleMode.Dpi };
        dialog.Controls.Add(Ui.Grid(table));
        dialog.ShowDialog(this);
    }

    private void OrderStatus(DataRow row)
    {
        using EditDialog dialog = new("Статус заказа");
        ComboBox status = dialog.Select("Новый статус", [new(0,"Начать сборку"),new(1,"Готов"),new(2,"Выдан при самовывозе"),new(3,"Отменён")]);
        string[] codes = ["assembling","ready","delivered","cancelled"];
        dialog.Save(() => Db.Scalar(connection,"select public.fs_order_status(@id,@status)",null,
            ("id", Convert.ToInt32(row["Номер"])), ("status",codes[Ui.Id(status)])));
        if (dialog.ShowDialog(this) == DialogResult.OK) ShowOrders("Заказы");
    }

    private void DeleteOrder(DataRow row)
    {
        if (Convert.ToString(row["_status"]) != "new")
            throw new InvalidOperationException("Удалить можно только новый заказ без истории выполнения.");
        int id = Convert.ToInt32(row["Номер"]);
        if (MessageBox.Show(this,$"Удалить заказ №{id}, его позиции и незапущенные назначения?",
            "Удаление заказа",MessageBoxButtons.YesNo,MessageBoxIcon.Question,MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
        Db.Scalar(connection,"select public.fs_delete_order(@id)",null,("id",id));
        ShowOrders("Заказы");
    }

    private void AssignFlorist(int orderId)
    {
        Db.Scalar(connection,"select public.fs_assign_order(@id)",null,("id",orderId));
        ShowOrders("Заказы");
    }

    private void ShowAssignments()
    {
        DataTable table = Db.Query(connection,"""
            select a.assignment_id as "Задание",a.order_id as "Заказ",e.full_name as "Флорист",
                a.planned_start as "План начала",a.planned_end as "План завершения",a.started_at as "Начато",a.completed_at as "Завершено",
                case a.status when 'assigned' then 'Назначено' when 'in_progress' then 'Выполняется'
                    when 'completed' then 'Выполнено' when 'cancelled' then 'Отменено' else a.status end as "Статус"
            from public.order_assignments a left join public.fs_employee_names() e using(employee_id)
            order by a.assigned_at desc
            """);
        TablePage("Задания на сборку",table,ShowAssignments,
            ("Состав заказа",grid=>OrderDetails(Convert.ToInt32(Ui.Selected(grid)["Заказ"])),true),
            ("Начать сборку",grid=>AssemblyAction(Ui.Selected(grid),false),role=="Флорист" || IsAdmin),
            ("Завершить сборку",grid=>AssemblyAction(Ui.Selected(grid),true),role=="Флорист" || IsAdmin));
    }

    private void AssemblyAction(DataRow row,bool completed)
    {
        Db.Scalar(connection,"select public.fs_assembly_action(@id,@complete)",null,
            ("id",Convert.ToInt32(row["Задание"])),("complete",completed));
        ShowAssignments();
    }

    private void ShowDeliveries()
    {
        DataTable table = Db.Query(connection,"""
            select d.delivery_id as "Доставка",d.order_id as "Заказ",e.full_name as "Курьер",
                o.delivery_address as "Адрес",d.scheduled_delivery_at as "Время доставки",
                d.started_at as "Начато",d.completed_at as "Завершено",
                case d.status when 'assigned' then 'Назначена' when 'pending' then 'Ожидает'
                    when 'in_progress' then 'Доставляется' when 'completed' then 'Выполнена'
                    when 'cancelled' then 'Отменена' else d.status end as "Статус"
            from public.delivery_assignments d join public.orders o using(order_id)
            left join public.fs_employee_names() e on e.employee_id=d.courier_employee_id
            order by d.scheduled_delivery_at desc nulls last,d.delivery_id desc
            """);
        TablePage("Доставки",table,ShowDeliveries,
            ("Назначить доставку",_=>AssignDelivery(),Manages),
            ("Начать доставку",grid=>DeliveryAction(Ui.Selected(grid),false),IsAdmin || role=="Курьер"),
            ("Завершить доставку",grid=>DeliveryAction(Ui.Selected(grid),true),IsAdmin || role=="Курьер"));
    }

    private void AssignDelivery()
    {
        using EditDialog dialog = new("Назначение доставки");
        ComboBox order = dialog.Select("Заказ",Ui.Choices(connection,"""
            select o.order_id,'№' || o.order_id || ' — ' || o.delivery_address
            from public.orders o where o.order_type='delivery' and o.status in ('new','assembling','ready')
                and not exists(select 1 from public.delivery_assignments d where d.order_id=o.order_id and d.status<>'cancelled')
            order by o.order_id
            """));
        DateTimePicker scheduled = dialog.Date("Время доставки",DateTime.Now.AddHours(1),false,true);
        dialog.Field("Назначение",new Label { Text="Свободный курьер подбирается по сменам и занятости.",AutoSize=true });
        dialog.Save(()=>Db.Scalar(connection,"select public.fs_assign_delivery(@id,@at)",null,
            ("id",Ui.Id(order)),("at",scheduled.Value.ToUniversalTime())));
        if (dialog.ShowDialog(this)==DialogResult.OK) ShowDeliveries();
    }

    private void DeliveryAction(DataRow row,bool completed)
    {
        Db.Scalar(connection,"select public.fs_delivery_action(@id,@complete)",null,
            ("id",Convert.ToInt32(row["Доставка"])),("complete",completed));
        ShowDeliveries();
    }
}
