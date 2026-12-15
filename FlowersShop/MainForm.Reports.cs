using System.Data;

namespace FlowersShop;

public partial class MainForm
{
    private void ShowReports()
    {
        if(!IsAdmin && role!="Аналитик") throw new InvalidOperationException("Отчёты доступны администратору и аналитику.");
        string[] names=["Общие показатели сети","Доход магазинов","Популярность букетов","Производительность сотрудников","Удовлетворённость клиентов"];
        string[] queries=[
            """
            select 'Стоимость завершённых заказов, руб.' as "Показатель",
                coalesce(sum(total_amount) filter(where status='delivered'),0) as "Значение" from public.order_totals
            union all select 'Успешно завершённых заказов',count(*) from public.orders where status='delivered'
            union all select 'Среднее время завершённой сборки, мин.',
                round(avg(extract(epoch from(completed_at-started_at))/60),2)
                from public.order_assignments where status='completed' and completed_at>=started_at
            union all select 'Средняя оценка удовлетворённости',round(avg(rating),2) from public.customer_feedback
            union all select 'Количество отзывов',count(*) from public.customer_feedback
            """,
            """
            select concat_ws(', ',c.city_name,s.address) as "Магазин",r.total_orders as "Всего заказов",
                (select count(*) from public.orders o where o.store_id=s.store_id and o.status='delivered') as "Успешно завершено",
                r.delivered_order_amount as "Стоимость завершённых заказов, руб."
            from public.store_sales_report r join public.stores s using(store_id) join public.cities c using(city_id)
            order by c.city_name,s.address
            """,
            """
            select p.product_name as "Букет или композиция",case p.category when 'bouquet' then 'Букет'
                when 'composition' then 'Композиция' else p.category end as "Категория",
                count(distinct o.order_id) as "Завершённых заказов",sum(i.quantity) as "Продано, шт.",
                sum(i.quantity*i.unit_price) as "Стоимость, руб."
            from public.order_items i join public.orders o using(order_id)
            join public.store_products sp using(store_product_id) join public.products p using(product_id)
            where o.status='delivered' group by p.product_id,p.product_name,p.category order by sum(i.quantity) desc,p.product_name
            """,
            """
            select concat_ws(' ',e.last_name,e.first_name,e.middle_name) as "Сотрудник",
                f.total_assignments as "Всего заданий",f.completed_assignments as "Выполнено заданий",
                f.avg_assembly_minutes as "Средняя сборка, мин.",f.avg_customer_rating as "Средняя оценка клиентов"
            from public.florist_performance f join public.employees e using(employee_id)
            order by f.completed_assignments desc,e.last_name
            """,
            """
            select concat_ws(', ',c.city_name,s.address) as "Магазин",count(cf.feedback_id) as "Отзывов",
                round(avg(cf.rating),2) as "Средняя оценка",min(cf.rating) as "Минимальная оценка",max(cf.rating) as "Максимальная оценка"
            from public.stores s join public.cities c using(city_id)
            left join public.orders o using(store_id) left join public.customer_feedback cf using(order_id)
            group by s.store_id,c.city_name,s.address order by c.city_name,s.address
            """
        ];
        ClearContent();
        TableLayoutPanel layout=new() { Dock=DockStyle.Fill,ColumnCount=1,RowCount=4 };
        layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,100));
        layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        layout.RowStyles.Add(new RowStyle(SizeType.Percent,100));
        layout.Controls.Add(new Label { Text="Отчёты",AutoSize=true,Font=new Font("Segoe UI",22F,FontStyle.Bold),ForeColor=green });
        FlowLayoutPanel actions=new() { Dock=DockStyle.Fill,AutoSize=true,WrapContents=true };
        ComboBox report=new() { DropDownStyle=ComboBoxStyle.DropDownList,Width=350,Margin=new Padding(4,10,4,4) };
        report.Items.AddRange(names);
        actions.Controls.Add(report);
        DataTable? current=null;
        DataGridView? grid=null;
        void Load()
        {
            Run(()=>
            {
                DataTable next=Db.Query(connection,queries[report.SelectedIndex]);
                grid?.Dispose();
                current?.Dispose();
                current=next;
                grid=Ui.Grid(next);
                layout.Controls.Add(grid,0,3);
            });
        }
        actions.Controls.Add(Ui.Button("Сформировать",Load));
        actions.Controls.Add(Ui.Button("Выгрузить Excel",()=>Run(()=>
        {
            if(current is null) throw new InvalidOperationException("Сначала сформируйте отчёт.");
            using SaveFileDialog save=new() { Filter="Книга Excel (*.xlsx)|*.xlsx",DefaultExt="xlsx",AddExtension=true,
                FileName=$"FlowersShop_{DateTime.Now:yyyyMMdd_HHmm}.xlsx",OverwritePrompt=true };
            if(save.ShowDialog(this)!=DialogResult.OK) return;
            ExcelExport.Write(save.FileName,current,names[report.SelectedIndex],ReportNote);
            MessageBox.Show(this,"Отчёт сохранён в Excel.","FlowersShop");
        })));
        layout.Controls.Add(actions,0,1);
        layout.Controls.Add(new Label { Text=ReportNote,AutoSize=true,MaximumSize=new Size(1000,0),Margin=new Padding(4,8,4,16) },0,2);
        content.Controls.Add(layout);
        report.SelectedIndexChanged+=(_,_)=>Load();
        report.SelectedIndex=0;
    }

    private const string ReportNote="Расчёт дохода: сумма позиций заказов со статусом «Завершён» (delivered), включая выданный самовывоз. " +
        "Отдельного учёта платежей в БД нет: показатель отражает стоимость завершённых продаж, а не подтверждённую оплату. " +
        "Время сборки рассчитывается по началу и завершению выполненных заданий.";
}
