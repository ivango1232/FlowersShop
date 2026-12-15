using System.Data;
using System.Text.Json;
using Npgsql;

namespace FlowersShop;

public partial class OrderForm
{
    private readonly int? orderId;
    private string? originalVersion;
    private DateTime? originalRequestedTime;

    private void LoadOrder(int id)
    {
        DataTable headers=Db.Query(connection,"""
            select *,xmin::text as version from public.orders where order_id=@id
            """,("id",id));
        if(headers.Rows.Count!=1) throw new InvalidOperationException("Заказ недоступен.");
        DataRow row=headers.Rows[0];
        if(Convert.ToString(row["status"])!="new") throw new InvalidOperationException("Редактировать состав можно только у нового заказа.");
        originalVersion=Convert.ToString(row["version"]);
        storeBox.SelectedItem=storeBox.Items.Cast<Choice>().FirstOrDefault(c=>c.Id==Convert.ToInt32(row["store_id"]));
        storeBox.Enabled=false;
        LoadProducts();
        if(row["customer_id"]!=DBNull.Value)
            customerBox.SelectedItem=customerBox.Items.Cast<Choice>().FirstOrDefault(c=>c.Id==Convert.ToInt32(row["customer_id"]));
        typeBox.SelectedIndex=Convert.ToString(row["order_type"])=="delivery" ? 1 : 0;
        addressBox.Text=Convert.ToString(row["delivery_address"]);
        requestsBox.Text=Convert.ToString(row["special_requests"]);
        if(row["requested_time"] is DateTime requested)
        {
            originalRequestedTime=DateTime.SpecifyKind(requested,DateTimeKind.Utc);
            requestedBox.Value=originalRequestedTime.Value.ToLocalTime();
            requestedBox.Checked=true;
        }
        DataTable lines=Db.Query(connection,"""
            select i.store_product_id,p.product_name,i.unit_price,i.quantity
            from public.order_items i join public.store_products sp using(store_product_id)
            join public.products p using(product_id) where i.order_id=@id order by i.order_item_id
            """,("id",id));
        foreach(DataRow line in lines.Rows)
            items.Add(new OrderLine(new Product(Convert.ToInt32(line[0]),Convert.ToString(line[1]) ?? "",Convert.ToDecimal(line[2])),Convert.ToInt32(line[3])));
        RefreshItems();
        Text=$"FlowersShop — Редактирование заказа №{id}";
    }

    private string BasketJson() => JsonSerializer.Serialize(items.Select(item=>new { store_product_id=item.Product.Id, quantity=item.Quantity }));

    private static DateTime OptionTime(DataRow row,string column) =>
        DateTime.SpecifyKind(row.Field<DateTime>(column),DateTimeKind.Utc);

    private static DateTime ReceiptTime(DataRow row,bool delivery,DateTime? requested)
    {
        DateTime availableAt=OptionTime(row,delivery ? "delivery_at" : "end_at");
        return !delivery && requested is DateTime preferred && preferred>availableAt ? preferred : availableAt;
    }

    private (DataRow Row,DateTime? AgreedTime)? FindOption(Choice store,bool delivery,DateTime? requested)
    {
        DateTime now=DateTime.UtcNow;
        DataTable options=Db.Query(connection,"""
            select * from public.fs_order_options(@store,@items::jsonb,@requested::timestamptz,@delivery,@exclude)
            """,("store",store.Id),("items",BasketJson()),("requested",requested),("delivery",delivery),("exclude",orderId ?? 0));
        DataRow? current=options.AsEnumerable().FirstOrDefault(row=>row.Field<int>("store_id")==store.Id);
        if(current is not null && current.Field<bool>("available"))
        {
            bool fits=requested.HasValue ? ReceiptTime(current,delivery,requested)==requested.Value :
                OptionTime(current,"start_at")<=now.AddMinutes(1)
                && (!delivery || OptionTime(current,"delivery_at")<=OptionTime(current,"end_at").AddMinutes(1));
            if(fits) return (current,requested);
        }

        DataRow[] available=options.AsEnumerable().Where(row=>row.Field<bool>("available")).ToArray();
        if(available.Length==0)
            throw new InvalidOperationException("Подходящих вариантов нет. " + (current?.Field<string>("reason") ?? "Проверьте материалы и расписание смен."));

        DataTable display=new();
        display.Columns.Add("_index",typeof(int));
        display.Columns.Add("Магазин");
        display.Columns.Add("Начало сборки",typeof(DateTime));
        display.Columns.Add("Готовность",typeof(DateTime));
        display.Columns.Add(delivery ? "Доставка" : "Самовывоз",typeof(DateTime));
        display.Columns.Add("Результат");
        for(int index=0;index<available.Length;index++)
        {
            DataRow row=available[index];
            int candidateStore=row.Field<int>("store_id");
            bool canSave=CanUseStore(candidateStore,store.Id);
            display.Rows.Add(index,row["store_name"],OptionTime(row,"start_at").ToLocalTime(),OptionTime(row,"end_at").ToLocalTime(),
                ReceiptTime(row,delivery,requested).ToLocalTime(),canSave ? row["reason"] : "Обратитесь в этот магазин");
        }
        using EditDialog dialog=CreateOptionsDialog(display,out DataGridView grid);
        DataRow? selected=null;
        dialog.Save(()=>
        {
            DataRow option=available[Ui.Selected(grid).Field<int>("_index")];
            if(!CanUseStore(option.Field<int>("store_id"),store.Id))
                throw new InvalidOperationException("Для оформления заказа по этому варианту обратитесь в указанный магазин.");
            selected=option;
        });
        if(dialog.ShowDialog(this)!=DialogResult.OK || selected is null) return null;
        return (selected,ReceiptTime(selected,delivery,requested));
    }

    private EditDialog CreateOptionsDialog(DataTable display,out DataGridView grid)
    {
        TableLayoutPanel layout=new() { Dock=DockStyle.Fill, ColumnCount=1, RowCount=3, Padding=new Padding(16,12,16,0) };
        layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,100));
        layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        layout.RowStyles.Add(new RowStyle(SizeType.Percent,100));
        layout.Controls.Add(new Label
        {
            AutoSize=true, Dock=DockStyle.Fill, Margin=new Padding(0,0,0,10),
            Text="Для всего состава проверены материалы, смены и занятость сотрудников.\nВыберите доступное время или магазин в том же городе."
        },0,0);
        layout.Controls.Add(new Label { Text="Варианты", AutoSize=true, Margin=new Padding(0,0,0,6) },0,1);

        grid=Ui.Grid(display);
        grid.AccessibleName="Варианты";
        grid.Margin=new Padding(0);
        grid.AutoSizeColumnsMode=DataGridViewAutoSizeColumnsMode.Fill;
        grid.ColumnHeadersHeightSizeMode=DataGridViewColumnHeadersHeightSizeMode.AutoSize;
        grid.ColumnHeadersDefaultCellStyle.WrapMode=DataGridViewTriState.True;
        grid.DefaultCellStyle.WrapMode=DataGridViewTriState.True;
        layout.Controls.Add(grid,0,2);

        EditDialog dialog=new("Доступные варианты заказа",layout,this,new Size(1200,450),new Size(900,350));
        dialog.SaveButton.Text="Выбрать вариант";
        return dialog;
    }

    private bool CanUseStore(int candidate,int current) =>
        (!orderId.HasValue || candidate==current) && storeBox.Items.Cast<Choice>().Any(choice=>choice.Id==candidate);

    private static DateTime AtMinute(DateTime value) => value.AddTicks(-(value.Ticks % TimeSpan.TicksPerMinute));

    private DateTime? RequestedTime()
    {
        if(!requestedBox.Checked) return null;
        DateTime local=DateTime.SpecifyKind(AtMinute(requestedBox.Value),DateTimeKind.Unspecified);
        if(originalRequestedTime is DateTime original && AtMinute(original.ToLocalTime())==local) return original;
        if(TimeZoneInfo.Local.IsInvalidTime(local)) throw new InvalidOperationException("Выберите существующее местное время.");
        return TimeZoneInfo.ConvertTimeToUtc(local);
    }

    private void SaveOrder()
    {
        try
        {
            if(storeBox.SelectedItem is not Choice store || customerBox.SelectedItem is not Choice customer || items.Count==0)
                throw new InvalidOperationException("Выберите магазин и добавьте позиции заказа.");
            if(items.Any(item=>item.Quantity<=0 || item.Quantity>1000))
                throw new InvalidOperationException("Количество каждой позиции должно быть от 1 до 1000.");
            bool delivery=typeBox.SelectedIndex==1;
            string address=addressBox.Text.Trim();
            if(delivery && (address.Length<8 || !address.Any(char.IsDigit) || !address.Any(char.IsLetter) || address.Length>250))
                throw new InvalidOperationException("Укажите полный адрес доставки с названием улицы и номером дома.");
            DateTime? requested=RequestedTime();
            if(requested<DateTime.UtcNow.AddMinutes(-1))
                throw new InvalidOperationException("Желаемое время не может быть в прошлом.");
            if(FindOption(store,delivery,requested) is not { } selection) return;
            DataRow option=selection.Row;
            int targetStore=option.Field<int>("store_id");
            DateTime plannedStart=OptionTime(option,"start_at");
            DateTime? plannedDelivery=delivery ? OptionTime(option,"delivery_at") : null;
            IReadOnlyList<OrderLine> selectedItems=items;
            if(targetStore!=store.Id)
            {
                List<Dictionary<string,int>> remapped=JsonSerializer.Deserialize<List<Dictionary<string,int>>>(option.Field<string>("items") ?? "[]") ?? [];
                DataTable products=Db.Query(connection,"""
                    select store_product_id,product_name,price from public.get_store_product_availability(@store)
                    """,("store",targetStore));
                var byId=products.AsEnumerable().ToDictionary(row=>row.Field<int>("store_product_id"));
                List<OrderLine> alternativeItems=[];
                if(remapped.Count!=items.Count) throw new InvalidOperationException("Ассортимент изменился. Проверьте заказ.");
                foreach(var line in remapped)
                {
                    int productId=line["store_product_id"];
                    if(!byId.TryGetValue(productId,out DataRow? product)) throw new InvalidOperationException("Ассортимент изменился. Проверьте заказ.");
                    alternativeItems.Add(new OrderLine(new Product(productId,product.Field<string>("product_name") ?? "",product.Field<decimal>("price")),line["quantity"]));
                }
                decimal total=alternativeItems.Sum(item=>item.Product.Price*item.Quantity);
                if(MessageBox.Show(this,$"Стоимость в выбранном магазине: {total:N2} ₽. Сохранить заказ?","FlowersShop",MessageBoxButtons.YesNo)!=DialogResult.Yes) return;
                selectedItems=alternativeItems;
            }
            using NpgsqlTransaction transaction=connection.BeginTransaction();
            Db.Scalar(connection,"select pg_advisory_xact_lock(73466201)",transaction);
            if(orderId.HasValue)
                Db.Scalar(connection,"select public.fs_prepare_order_edit(@id,@version)",transaction,("id",orderId.Value),("version",originalVersion));
            string sql=orderId.HasValue ? """
                update public.orders set customer_id=@customer,order_type=@type,requested_time=@requested,
                    delivery_address=@address,special_requests=@notes where order_id=@id and status='new' returning order_id
                """ : """
                insert into public.orders(customer_id,store_id,order_type,order_date,requested_time,delivery_address,status,special_requests)
                values(@customer,@store,@type,now(),@requested,@address,'new',@notes) returning order_id
                """;
            object? result=Db.Scalar(connection,sql,transaction,("customer",customer.Id==0 ? null : customer.Id),
                ("store",targetStore),("type",delivery ? "delivery" : "pickup"),("requested",selection.AgreedTime),
                ("address",delivery ? address : null),("notes",string.IsNullOrWhiteSpace(requestsBox.Text) ? null : requestsBox.Text.Trim()),("id",orderId ?? 0));
            if(result is null) throw new InvalidOperationException("Заказ изменён или недоступен.");
            int id=Convert.ToInt32(result);
            if(orderId.HasValue)
                Db.Execute(connection,"delete from public.order_items where order_id=@id and not(store_product_id=any(@products))",transaction,
                    ("id",id),("products",selectedItems.Select(item=>item.Product.Id).ToArray()));
            foreach(OrderLine item in selectedItems)
            {
                string itemSql=orderId.HasValue ? """
                    insert into public.order_items(order_id,store_product_id,quantity,unit_price)
                    select @id,sp.store_product_id,@quantity,sp.price from public.store_products sp
                    where sp.store_product_id=@product and sp.store_id=@store and sp.price=@price
                    on conflict(order_id,store_product_id) do update set quantity=excluded.quantity
                    """ : """
                    insert into public.order_items(order_id,store_product_id,quantity,unit_price)
                    select @id,sp.store_product_id,@quantity,sp.price from public.store_products sp
                    where sp.store_product_id=@product and sp.store_id=@store and sp.price=@price
                    """;
                if(Db.Execute(connection,itemSql,transaction,("id",id),("product",item.Product.Id),("store",targetStore),
                    ("quantity",item.Quantity),("price",item.Product.Price))!=1)
                    throw new InvalidOperationException("Товар недоступен или цена изменилась. Откройте заказ заново.");
            }
            Db.Scalar(connection,"select public.fs_schedule_order(@id,@start,@delivery_at::timestamptz)",transaction,
                ("id",id),("start",plannedStart),("delivery_at",plannedDelivery));
            transaction.Commit();
            MessageBox.Show(this,$"Заказ №{id} сохранён.","FlowersShop",MessageBoxButtons.OK,MessageBoxIcon.Information);
            DialogResult=DialogResult.OK;
            Close();
        }
        catch(Exception ex) { Ui.Error(this,ex); }
    }
}
