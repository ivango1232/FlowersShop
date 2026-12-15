using System.Data;
using Npgsql;

namespace FlowersShop;

internal sealed class ProductForm : EditDialog
{
    internal ProductForm(NpgsqlConnection connection,int? storeProductId=null) : base("Ассортимент",900)
    {
        DataRow? current=null;
        if(storeProductId.HasValue)
        {
            DataTable rows=Db.Query(connection,"""
                select sp.*,p.product_name,p.category,p.assembly_time_minutes,p.notes from public.store_products sp
                join public.products p using(product_id) where sp.store_product_id=@id
                """,("id",storeProductId.Value));
            if(rows.Rows.Count!=1) throw new InvalidOperationException("Позиция ассортимента недоступна.");
            current=rows.Rows[0];
        }
        ComboBox store=Select("Магазин",Ui.Choices(connection,"""
            select s.store_id,concat_ws(', ',c.city_name,s.address) from public.stores s join public.cities c using(city_id)
            order by c.city_name,s.address
            """),current is null ? null : Convert.ToInt32(current["store_id"]));
        List<Choice> products=[new(0,"Создать новый букет или композицию")];
        products.AddRange(Ui.Choices(connection,"select product_id,product_name from public.products order by product_name"));
        ComboBox product=Select("Товар",products,current is null ? 0 : Convert.ToInt32(current["product_id"]));
        TextBox name=TextField("Название",current is null ? "" : Convert.ToString(current["product_name"]) ?? "",150);
        ComboBox category=Select("Категория",[new(0,"Букет"),new(1,"Композиция")],current is not null && Convert.ToString(current["category"])=="composition" ? 1 : 0);
        NumericUpDown price=Number("Цена, руб.",current is null ? 1 : Convert.ToDecimal(current["price"]),0.01m);
        NumericUpDown minutes=Number("Сборка, минут",current is null ? 15 : Convert.ToInt32(current["assembly_time_minutes"]),1,1440,0);
        TextBox notes=TextField("Описание",current is null ? "" : Convert.ToString(current["notes"]) ?? "",2000);
        Field("Общий состав",new Label { AutoSize=true,Text="Название и состав товара общие для всех магазинов.\nЦена задаётся отдельно для выбранного магазина.\nНаличие рассчитывается по материалам автоматически." });
        DataTable recipe=new();
        recipe.Columns.Add("material_id",typeof(int));recipe.Columns.Add("quantity_required",typeof(decimal));
        DataGridView grid=Field("Материалы",new DataGridView { Height=220,AutoGenerateColumns=false,AllowUserToAddRows=true,
            AllowUserToDeleteRows=true,BackgroundColor=Color.White,RowHeadersVisible=false,AutoSizeColumnsMode=DataGridViewAutoSizeColumnsMode.Fill });
        List<Choice> materials=Ui.Choices(connection,"select material_id,material_name || ' (' || measurement_unit || ')' from public.materials order by material_name");
        grid.Columns.Add(new DataGridViewComboBoxColumn { Name="Материал",HeaderText="Материал",DataPropertyName="material_id",
            DataSource=materials,DisplayMember="Name",ValueMember="Id",ValueType=typeof(int),FillWeight=70 });
        grid.Columns.Add(new DataGridViewTextBoxColumn { Name="Количество",HeaderText="Количество на единицу",DataPropertyName="quantity_required",ValueType=typeof(decimal),FillWeight=30 });
        grid.DataSource=recipe;
        grid.DataError+=(_,e)=>{ e.ThrowException=false; MessageBox.Show(this,"Выберите материал и введите положительное число.","FlowersShop"); };
        void LoadRecipe(int productId)
        {
            recipe.Clear();
            if(productId==0) return;
            DataTable rows=Db.Query(connection,"select material_id,quantity_required from public.product_materials where product_id=@id",("id",productId));
            foreach(DataRow row in rows.Rows) recipe.Rows.Add(row[0],row[1]);
        }
        if(current is not null) { store.Enabled=false; product.Enabled=false; LoadRecipe(Convert.ToInt32(current["product_id"])); }
        product.SelectedIndexChanged+=(_,_)=>
        {
            try
            {
                int id=Ui.Id(product);LoadRecipe(id);
                if(id==0) { name.Clear();notes.Clear();return; }
                DataRow row=Db.Query(connection,"select * from public.products where product_id=@id",("id",id)).Rows[0];
                name.Text=Convert.ToString(row["product_name"]);notes.Text=Convert.ToString(row["notes"]);
                category.SelectedIndex=Convert.ToString(row["category"])=="composition" ? 1 : 0;
                minutes.Value=Convert.ToDecimal(row["assembly_time_minutes"]);
            }
            catch(Exception ex) { Ui.Error(this,ex); }
        };
        Save(()=>
        {
            if(!grid.EndEdit()) throw new InvalidOperationException("Завершите ввод состава.");
            BindingContext?[recipe]?.EndCurrentEdit();
            DataRow[] lines=recipe.Rows.Cast<DataRow>().Where(r=>r.RowState!=DataRowState.Deleted).ToArray();
            if(lines.Length==0 || lines.Any(r=>r.IsNull(0) || r.IsNull(1) || Convert.ToDecimal(r[1])<=0))
                throw new InvalidOperationException("Добавьте материалы и положительное количество на единицу товара.");
            if(lines.Select(r=>Convert.ToInt32(r[0])).Distinct().Count()!=lines.Length)
                throw new InvalidOperationException("Объедините повторяющиеся материалы в одну строку.");
            using NpgsqlTransaction transaction=connection.BeginTransaction();
            int productId=Ui.Id(product);
            string sql=productId==0 ? """
                insert into public.products(product_name,category,assembly_time_minutes,notes) values(@name,@category,@minutes,@notes) returning product_id
                """ : """
                update public.products set product_name=@name,category=@category,assembly_time_minutes=@minutes,notes=@notes where product_id=@id returning product_id
                """;
            object? result=Db.Scalar(connection,sql,transaction,("name",Ui.Required(name,"Название")),("category",Ui.Id(category)==0 ? "bouquet" : "composition"),
                ("minutes",(int)minutes.Value),("notes",Ui.Optional(notes)),("id",productId));
            if(result is null) throw new InvalidOperationException("Товар недоступен.");
            productId=Convert.ToInt32(result);
            Db.Execute(connection,"delete from public.product_materials where product_id=@id and not(material_id=any(@materials))",transaction,
                ("id",productId),("materials",lines.Select(r=>Convert.ToInt32(r[0])).ToArray()));
            foreach(DataRow line in lines)
                Db.Execute(connection,"""
                    insert into public.product_materials(product_id,material_id,quantity_required) values(@id,@material,@quantity)
                    on conflict(product_id,material_id) do update set quantity_required=excluded.quantity_required
                    """,transaction,("id",productId),("material",Convert.ToInt32(line[0])),("quantity",Convert.ToDecimal(line[1])));
            Db.Execute(connection,storeProductId.HasValue ? "update public.store_products set price=@price where store_product_id=@sid" :
                "insert into public.store_products(store_id,product_id,price) values(@store,@id,@price)",transaction,
                ("sid",storeProductId ?? 0),("store",Ui.Id(store)),("id",productId),("price",price.Value));
            transaction.Commit();
        });
    }
}
