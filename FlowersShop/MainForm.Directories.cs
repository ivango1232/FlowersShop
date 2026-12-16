using System.Data;
using Npgsql;

namespace FlowersShop;

public partial class MainForm
{
    private void EditProduct(int? id)
    {
        using ProductForm dialog=new(connection,id);
        if(dialog.ShowDialog(this)==DialogResult.OK) ShowAssortment();
    }

    private void ShowDirectory(string section)
    {
        string sql = section switch
        {
            "Клиенты" => """
                select customer_id as "_id",last_name as "Фамилия",first_name as "Имя",middle_name as "Отчество",
                    phone as "Телефон",email as "Электронная почта",notes as "Примечание"
                from public.customers order by last_name,first_name
                """,
            "Магазины" => """
                select s.store_id as "_id",s.city_id as "_city",s.store_name as "Название",c.city_name as "Город",
                    s.address as "Адрес",s.postal_code as "Индекс",s.phone as "Телефон",
                    (select count(*) from public.employees_stores es where es.store_id=s.store_id) as "Сотрудников"
                from public.stores s join public.cities c using(city_id) order by c.city_name,s.address
                """,
            "Сотрудники" => """
                select e.employee_id as "_id",e.position_id as "_position",e.last_name as "Фамилия",e.first_name as "Имя",
                    e.middle_name as "Отчество",jp.position_name as "Должность",e.phone as "Телефон",e.email as "Электронная почта",
                    e.birth_date as "Дата рождения",extract(year from age(e.birth_date))::int as "Возраст",
                    e.hire_date as "Дата приёма на работу",
                    extract(year from age(current_date, e.hire_date))::int as "Стаж, лет",e.salary as "Зарплата, руб.",e.notes as "Краткая информация",
                    (select string_agg(concat_ws(', ',c.city_name,s.address),'; ' order by s.store_id)
                    from public.employees_stores es join public.stores s using(store_id) join public.cities c using(city_id)
                    where es.employee_id=e.employee_id) as "Место работы"
                from public.employees e join public.job_positions jp using(position_id) order by e.last_name,e.first_name
                """,
            "Поставщики" => """
                select supplier_name as "Поставщик",concat_ws(' ',contact_last_name,contact_first_name,contact_middle_name) as "Контактное лицо",
                    phone as "Телефон",email as "Электронная почта",address as "Адрес",notes as "Примечание"
                from public.suppliers order by supplier_name
                """,
            _ => throw new InvalidOperationException("Раздел недоступен.")
        };
        bool editable = IsAdmin || section == "Клиенты" && role is "Менеджер" or "Продавец";
        TablePage(section, Db.Query(connection,sql), () => ShowDirectory(section),
            ("Добавить", _ => EditDirectory(section,null),editable && section!="Поставщики"),
            ("Редактировать", grid => EditDirectory(section,Ui.Selected(grid)),editable && section!="Поставщики"),
            ("Добавить смену", grid => AddShift(Ui.Selected(grid)),IsAdmin && section=="Сотрудники"));
    }

    private void AddShift(DataRow employee)
    {
        using EditDialog dialog=new("Смена сотрудника");
        int employeeId=Convert.ToInt32(employee["_id"]);
        dialog.Field("Сотрудник",new Label { AutoSize=true,Text=Value(employee,"Фамилия")+" "+Value(employee,"Имя") });
        ComboBox store=dialog.Select("Магазин",Ui.Choices(connection,"""
            select s.store_id,concat_ws(', ',c.city_name,s.address) from public.employees_stores es
            join public.stores s using(store_id) join public.cities c using(city_id) where es.employee_id=@id
            order by c.city_name,s.address
            """,("id",employeeId)));
        DateTimePicker start=dialog.Date("Начало смены",DateTime.Now,false,true);
        DateTimePicker end=dialog.Date("Конец смены",DateTime.Now.AddHours(8),false,true);
        dialog.Save(()=>
        {
            if(end.Value<=start.Value) throw new InvalidOperationException("Конец смены должен быть позже начала.");
            Db.Execute(connection,"""
                insert into public.employee_shifts(employee_id,store_id,shift_start,shift_end,status)
                values(@employee,@store,@start,@end,'scheduled')
                """,null,("employee",employeeId),("store",Ui.Id(store)),("start",start.Value.ToUniversalTime()),("end",end.Value.ToUniversalTime()));
        });
        dialog.ShowDialog(this);
    }

    private void EditDirectory(string section,DataRow? row)
    {
        switch(section)
        {
            case "Клиенты": EditCustomer(row); break;
            case "Магазины": EditStore(row); break;
            case "Сотрудники": EditEmployee(row); break;
        }
    }

    private static string Value(DataRow? row,string column) => row?[column] is object value && value != DBNull.Value ? Convert.ToString(value) ?? "" : "";

    private void EditCustomer(DataRow? row)
    {
        using EditDialog dialog = new(row is null ? "Новый клиент" : "Контактные данные клиента");
        TextBox last = dialog.TextField("Фамилия",Value(row,"Фамилия"),100);
        TextBox first = dialog.TextField("Имя",Value(row,"Имя"),100);
        TextBox middle = dialog.TextField("Отчество",Value(row,"Отчество"),100);
        TextBox phone = dialog.TextField("Телефон",Value(row,"Телефон"),20);
        TextBox email = dialog.TextField("Электронная почта",Value(row,"Электронная почта"),150);
        TextBox notes = dialog.TextField("Примечание",Value(row,"Примечание"),1000);
        dialog.Save(()=>
        {
            string sql = row is null ? """
                insert into public.customers(last_name,first_name,middle_name,phone,email,notes)
                values(@last,@first,@middle,@phone,@email,@notes)
                """ : """
                update public.customers set last_name=@last,first_name=@first,middle_name=@middle,phone=@phone,email=@email,notes=@notes
                where customer_id=@id
                """;
            int changed = Db.Execute(connection,sql,null,("last",Ui.Required(last,"Фамилия")),("first",Ui.Required(first,"Имя")),
                ("middle",Ui.Optional(middle)),("phone",Ui.Phone(phone)),("email",Ui.Email(email)),("notes",Ui.Optional(notes)),
                ("id",row is null ? 0 : Convert.ToInt32(row["_id"])));
            if(changed!=1) throw new InvalidOperationException("Запись недоступна или изменена другим пользователем.");
        });
        if(dialog.ShowDialog(this)==DialogResult.OK) ShowDirectory("Клиенты");
    }

    private void EditStore(DataRow? row)
    {
        using EditDialog dialog = new(row is null ? "Новый магазин" : "Редактирование магазина");
        TextBox name = dialog.TextField("Название",Value(row,"Название"),100);
        ComboBox city = dialog.Select("Город",Ui.Choices(connection,"select city_id,city_name from public.cities order by city_name"),
            row is null ? null : Convert.ToInt32(row["_city"]));
        TextBox address = dialog.TextField("Полный адрес",Value(row,"Адрес"),250);
        TextBox postal = dialog.TextField("Почтовый индекс",Value(row,"Индекс"),6);
        TextBox phone = dialog.TextField("Телефон",Value(row,"Телефон"),20);
        dialog.Save(()=>
        {
            if(postal.Text.Length!=6 || postal.Text.Any(c=>!char.IsDigit(c)))
                throw new InvalidOperationException("Почтовый индекс должен состоять из 6 цифр.");
            string sql = row is null ? """
                insert into public.stores(store_name,city_id,address,postal_code,phone) values(@name,@city,@address,@postal,@phone)
                """ : """
                update public.stores set store_name=@name,city_id=@city,address=@address,postal_code=@postal,phone=@phone where store_id=@id
                """;
            if(Db.Execute(connection,sql,null,("name",Ui.Required(name,"Название")),("city",Ui.Id(city)),
                ("address",Ui.Required(address,"Адрес")),("postal",postal.Text), ("phone",Ui.Phone(phone)),
                ("id",row is null ? 0 : Convert.ToInt32(row["_id"])))!=1)
                throw new InvalidOperationException("Магазин недоступен.");
        });
        if(dialog.ShowDialog(this)==DialogResult.OK) ShowDirectory("Магазины");
    }

    private void EditEmployee(DataRow? row)
    {
        using EditDialog dialog = new(row is null ? "Новый сотрудник" : "Редактирование сотрудника",780);
        TextBox last=dialog.TextField("Фамилия",Value(row,"Фамилия"),100);
        TextBox first=dialog.TextField("Имя",Value(row,"Имя"),100);
        TextBox middle=dialog.TextField("Отчество",Value(row,"Отчество"),100);
        ComboBox position=dialog.Select("Должность",Ui.Choices(connection,"select position_id,position_name from public.job_positions order by position_name"),
            row is null ? null : Convert.ToInt32(row["_position"]));
        TextBox phone=dialog.TextField("Телефон",Value(row,"Телефон"),20);
        TextBox email=dialog.TextField("Электронная почта",Value(row,"Электронная почта"),150);
        DateTimePicker birth = dialog.Date("Дата рождения",
            row is null ? DateTime.Today.AddYears(-18) :
            row["Дата рождения"] is DateOnly birthDate
                ? birthDate.ToDateTime(TimeOnly.MinValue)
                : Convert.ToDateTime(row["Дата рождения"]));
        DateTimePicker hire = dialog.Date("Дата приёма на работу",
            row is null ? DateTime.Today :
            row["Дата приёма на работу"] is DateOnly date
                ? date.ToDateTime(TimeOnly.MinValue)
                : Convert.ToDateTime(row["Дата приёма на работу"]));
        NumericUpDown salary=dialog.Number("Зарплата, руб.",row is null ? 0 : Convert.ToDecimal(row["Зарплата, руб."]));
        TextBox notes=dialog.TextField("Краткая информация",Value(row,"Краткая информация"),2000);
        CheckedListBox stores=dialog.Field("Места работы\n(один город)",new CheckedListBox { Height=150,CheckOnClick=true,IntegralHeight=false });
        var currentStores=row is null ? new HashSet<int>() : Db.Query(connection,
            "select store_id from public.employees_stores where employee_id=@id",("id",Convert.ToInt32(row["_id"])))
            .AsEnumerable().Select(r=>Convert.ToInt32(r[0])).ToHashSet();
        foreach(Choice choice in Stores()) stores.Items.Add(choice,currentStores.Contains(choice.Id));
        dialog.Save(()=>
        {
            int age=DateTime.Today.Year-birth.Value.Year;
            if(birth.Value.Date>DateTime.Today.AddYears(-age)) age--;
            if (age < 16 || age > 100 ||
                hire.Value.Date > DateTime.Today ||
                hire.Value.Date < birth.Value.Date.AddYears(14))
                throw new InvalidOperationException("Проверьте возраст и дату приёма на работу.");
            int[] selected=stores.CheckedItems.Cast<Choice>().Select(c=>c.Id).ToArray();
            if(selected.Length==0) throw new InvalidOperationException("Выберите хотя бы один магазин.");
            if(Convert.ToInt32(Db.Scalar(connection,"select count(distinct city_id) from public.stores where store_id=any(@ids)",null,("ids",selected)))!=1)
                throw new InvalidOperationException("Места работы сотрудника должны находиться в одном городе.");
            using NpgsqlTransaction transaction=connection.BeginTransaction();
            string sql=row is null ? """
                insert into public.employees(last_name,first_name,middle_name,position_id,phone,email,salary,hire_date,birth_date,notes)
                values(@last,@first,@middle,@position,@phone,@email,@salary,@hire::date,@birth::date,@notes) returning employee_id
                """ : """
                update public.employees set last_name=@last,first_name=@first,middle_name=@middle,position_id=@position,phone=@phone,
                    email=@email,salary=@salary,hire_date=@hire::date,birth_date=@birth::date,notes=@notes
                where employee_id=@id returning employee_id
                """;
            object? result=Db.Scalar(connection,sql,transaction,("last",Ui.Required(last,"Фамилия")),("first",Ui.Required(first,"Имя")),
                ("middle",Ui.Optional(middle)),("position",Ui.Id(position)),("phone",Ui.Phone(phone)),("email",Ui.Email(email)),
                ("salary",salary.Value),("hire",DateOnly.FromDateTime(hire.Value)),("birth",birth.Value.Date),("notes",Ui.Optional(notes)),
                ("id",row is null ? 0 : Convert.ToInt32(row["_id"])));
            if(result is null) throw new InvalidOperationException("Сотрудник недоступен.");
            int id=Convert.ToInt32(result);
            Db.Execute(connection,"delete from public.employees_stores where employee_id=@id and not(store_id=any(@stores))",transaction,("id",id),("stores",selected));
            foreach(int store in selected)
                Db.Execute(connection,"insert into public.employees_stores(employee_id,store_id) values(@id,@store) on conflict do nothing",transaction,("id",id),("store",store));
            transaction.Commit();
        });
        if(dialog.ShowDialog(this)==DialogResult.OK) ShowDirectory("Сотрудники");
    }

    private void ShowUsers()
    {
        DataTable table=Db.Query(connection,"""
            select u.user_id as "_id",'u_' || replace(u.username,'.','_') as "Логин",e.full_name as "Сотрудник",
                case r.role_name when 'admin' then 'Администратор' when 'analyst' then 'Аналитик' when 'manager' then 'Менеджер'
                    when 'florist' then 'Флорист' when 'seller' then 'Продавец' when 'courier' then 'Курьер' else r.role_name end as "Роль",
                u.is_active as "Активен",u.created_at as "Создан"
            from public.app_users u left join public.fs_employee_names() e using(employee_id)
            left join public.user_roles ur using(user_id) left join public.app_roles r using(role_id) order by u.username
            """);
        TablePage("Пользователи",table,ShowUsers,("Зарегистрировать",_=>RegisterUser(),IsAdmin),
            ("Назначить роль",grid=>ChangeUserRole(Ui.Selected(grid)),IsAdmin));
    }

    private static List<Choice> UserRoles() => [new(0,"Администратор"),new(1,"Аналитик"),new(2,"Менеджер"),new(3,"Флорист"),new(4,"Продавец"),new(5,"Курьер")];
    private static readonly string[] RoleCodes=["flower_admin","flower_analyst","flower_manager","flower_florist","flower_seller","flower_courier"];

    private void RegisterUser()
    {
        using EditDialog dialog=new("Регистрация пользователя PostgreSQL");
        ComboBox employee=dialog.Select("Сотрудник",Employees());
        TextBox login=dialog.TextField("Логин PostgreSQL (u_...)","u_",63);
        TextBox password=dialog.Field("Пароль",new TextBox { UseSystemPasswordChar=true,MaxLength=128 });
        TextBox confirmation=dialog.Field("Подтверждение пароля",new TextBox { UseSystemPasswordChar=true,MaxLength=128 });
        ComboBox roleBox=dialog.Select("Роль",UserRoles());
        dialog.Save(()=>
        {
            if(password.Text!=confirmation.Text || password.Text.Length<10) throw new InvalidOperationException("Пароли должны совпадать и содержать минимум 10 символов.");
            try
            {
                Db.Scalar(connection,"select public.fs_register_user(@employee,@login,@password,@role)",null,
                    ("employee",Ui.Id(employee)),("login",Ui.Required(login,"Логин")),("password",password.Text),("role",RoleCodes[Ui.Id(roleBox)]));
            }
            catch(PostgresException ex) when(ex.SqlState!="P0001")
            { throw new InvalidOperationException("Регистрация отклонена. Проверьте установку серверной функции и уникальность логина."); }
            finally { password.Clear(); confirmation.Clear(); }
        });
        if(dialog.ShowDialog(this)==DialogResult.OK) ShowUsers();
        password.Clear(); confirmation.Clear();
    }

    private void ChangeUserRole(DataRow row)
    {
        using EditDialog dialog=new("Назначение роли");
        dialog.Field("Пользователь",new Label { Text=Value(row,"Логин"),AutoSize=true });
        ComboBox roleBox=dialog.Select("Роль",UserRoles());
        dialog.Save(()=>Db.Scalar(connection,"select public.fs_set_user_role(@id,@role)",null,
            ("id",Convert.ToInt32(row["_id"])),("role",RoleCodes[Ui.Id(roleBox)])));
        if(dialog.ShowDialog(this)==DialogResult.OK) ShowUsers();
    }
}
