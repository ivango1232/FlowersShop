using Npgsql;
using NpgsqlTypes;

namespace FlowersShop;

public partial class OrderForm : Form
{
    private readonly NpgsqlConnection connection;

    private readonly ComboBox storeBox = new();
    private readonly ComboBox customerBox = new();
    private readonly ComboBox typeBox = new();
    private readonly ComboBox productBox = new();

    private readonly NumericUpDown quantityBox = new();
    private readonly ListBox itemsBox = new();
    private readonly DateTimePicker requestedBox = new();

    private readonly TextBox addressBox = new();
    private readonly TextBox requestsBox = new();
    private readonly Label totalLabel = new();

    private readonly Color green = Color.FromArgb(53, 102, 71);

    private record Choice(int Id, string Name)
    {
        public override string ToString() => Name;
    }

    private record Product(int Id, string Name, decimal Price)
    {
        public override string ToString() =>
            $"{Name} — {Price:N2} ₽";
    }

    private record OrderLine(Product Product, int Quantity);

    private readonly List<OrderLine> items = new();

    public OrderForm(NpgsqlConnection connection, int? orderId = null)
    {
        this.connection = connection;
        this.orderId = orderId;

        Text = "FlowersShop — Новый заказ";
        StartPosition = FormStartPosition.CenterParent;
        ClientSize = new Size(780, 760);
        MinimumSize = new Size(600, 500);
        BackColor = Color.FromArgb(243, 247, 243);
        Font = new Font("Segoe UI", 11F);
        AutoScroll = true;
        AutoScaleMode = AutoScaleMode.Dpi;

        TableLayoutPanel layout = new()
        {
            Dock = DockStyle.Top,
            AutoSize = true,
            ColumnCount = 2,
            RowCount = 0,
            Padding = new Padding(20)
        };

        layout.ColumnStyles.Add(
            new ColumnStyle(SizeType.Percent, 32));

        layout.ColumnStyles.Add(
            new ColumnStyle(SizeType.Percent, 68));

        void AddRow(string name, Control control)
        {
            int row = layout.RowCount++;

            layout.RowStyles.Add(
                new RowStyle(SizeType.AutoSize));

            Label label = new()
            {
                Text = name,
                AutoSize = true,
                Anchor = AnchorStyles.Left,
                Margin = new Padding(5, 8, 5, 8)
            };

            control.Dock = DockStyle.Fill;
            control.Margin = new Padding(5, 8, 5, 8);

            layout.Controls.Add(label, 0, row);
            layout.Controls.Add(control, 1, row);
        }

        foreach (ComboBox box in new[]
        {
            storeBox, customerBox, typeBox, productBox
        })
        {
            box.DropDownStyle = ComboBoxStyle.DropDownList;
        }

        typeBox.Items.AddRange(new object[]
        {
            "Самовывоз",
            "Доставка"
        });

        typeBox.SelectedIndex = 0;

        quantityBox.Minimum = 1;
        quantityBox.Maximum = 1000;
        quantityBox.Value = 1;

        requestedBox.Format = DateTimePickerFormat.Custom;
        requestedBox.CustomFormat = "dd.MM.yyyy HH:mm";
        requestedBox.ShowCheckBox = true;
        requestedBox.Checked = false;

        addressBox.Enabled = false;

        requestsBox.Multiline = true;
        requestsBox.Height = 65;

        itemsBox.Height = 130;
        itemsBox.IntegralHeight = false;

        totalLabel.Text = "0,00 ₽";
        totalLabel.AutoSize = true;
        totalLabel.ForeColor = green;
        totalLabel.Font = new Font("Segoe UI", 16F, FontStyle.Bold);

        Button addButton = CreateButton("Добавить позицию");
        Button removeButton = CreateButton("Удалить позицию");
        Button saveButton = CreateButton("Сохранить заказ");
        Button cancelButton = CreateButton("Отмена");

        addButton.Click += (_, _) => AddItem();
        removeButton.Click += (_, _) => RemoveItem();
        saveButton.Click += (_, _) => SaveOrder();

        cancelButton.DialogResult = DialogResult.Cancel;
        CancelButton = cancelButton;

        typeBox.SelectedIndexChanged += (_, _) =>
        {
            addressBox.Enabled = typeBox.SelectedIndex == 1;
        };

        AddRow("Магазин", storeBox);
        AddRow("Клиент", customerBox);
        AddRow("Тип заказа", typeBox);
        AddRow("Желаемое время получения", requestedBox);
        AddRow("Адрес доставки", addressBox);
        AddRow("Букет", productBox);
        AddRow("Количество", quantityBox);
        AddRow("", addButton);
        AddRow("Состав заказа", itemsBox);
        AddRow("", removeButton);
        AddRow("Общая стоимость", totalLabel);
        AddRow("Особые пожелания", requestsBox);
        AddRow("", saveButton);
        AddRow("", cancelButton);

        Controls.Add(layout);

        Shown += (_, _) =>
        {
            try
            {
                LoadStores();
                LoadCustomers();
                LoadProducts();

                if (orderId.HasValue) LoadOrder(orderId.Value);

                storeBox.SelectedIndexChanged += (_, _) =>
                {
                    try
                    {
                        items.Clear();
                        RefreshItems();
                        LoadProducts();
                    }
                    catch (Exception ex)
                    {
                        MessageBox.Show(ex.Message);
                    }
                };
            }
            catch (Exception ex)
            {
                saveButton.Enabled = false;
                MessageBox.Show(
                    ex.Message,
                    "Ошибка загрузки данных"
                );
            }
        };
    }

    private Button CreateButton(string text)
    {
        Button button = new()
        {
            Text = text,
            AutoSize = true,
            MinimumSize = new Size(0, 42),
            BackColor = green,
            ForeColor = Color.White,
            FlatStyle = FlatStyle.Flat,
            UseVisualStyleBackColor = false,
            Cursor = Cursors.Hand
        };

        button.FlatAppearance.BorderSize = 0;

        return button;
    }

    private void LoadStores()
    {
        storeBox.Items.Clear();

        using NpgsqlCommand command = new(
            """
        select
            s.store_id,
            concat_ws(', ', c.city_name, s.address)
        from public.stores s
        join public.cities c
            on s.city_id = c.city_id
        where pg_has_role(session_user, 'flower_admin', 'member') or public.user_has_store_access(s.store_id)
        order by s.store_id;
        """,
            connection
        );

        using NpgsqlDataReader reader =
            command.ExecuteReader();

        while (reader.Read())
        {
            storeBox.Items.Add(
                new Choice(
                    reader.GetInt32(0),
                    reader.GetString(1)
                )
            );
        }

        reader.Close();

        if (storeBox.Items.Count > 0)
            storeBox.SelectedIndex = 0;
    }

    private void LoadCustomers()
    {
        customerBox.Items.Clear();

        customerBox.Items.Add(
            new Choice(0, "Без указания клиента")
        );

        using NpgsqlCommand command = new(
            """
            select
                customer_id,
                concat_ws(' ', last_name, first_name, middle_name)
            from public.customers
            order by last_name, first_name;
            """,
            connection
        );

        using NpgsqlDataReader reader =
            command.ExecuteReader();

        while (reader.Read())
        {
            customerBox.Items.Add(
                new Choice(
                    reader.GetInt32(0),
                    reader.GetString(1)
                )
            );
        }

        customerBox.SelectedIndex = 0;
    }

    private void LoadProducts()
    {
        productBox.Items.Clear();

        if (storeBox.SelectedItem is not Choice store)
            return;

        using NpgsqlCommand command = new(
            """
            select
                store_product_id,
                product_name,
                price
            from public.get_store_product_availability(@store_id)

            order by product_name;
            """,
            connection
        );

        command.Parameters.AddWithValue(
            "store_id", store.Id);

        using NpgsqlDataReader reader =
            command.ExecuteReader();

        while (reader.Read())
        {
            productBox.Items.Add(
                new Product(
                    reader.GetInt32(0),
                    reader.GetString(1),
                    reader.GetDecimal(2)
                )
            );
        }

        if (productBox.Items.Count > 0)
            productBox.SelectedIndex = 0;
    }

    private void AddItem()
    {
        if (productBox.SelectedItem is not Product product)
        {
            MessageBox.Show("Выберите доступный букет.");
            return;
        }

        int quantity = (int)quantityBox.Value;

        int index = items.FindIndex(
            item => item.Product.Id == product.Id
        );

        if (index >= 0)
        {
            OrderLine existing = items[index];

            items[index] = existing with
            {
                Quantity = existing.Quantity + quantity
            };
        }
        else
        {
            items.Add(new OrderLine(product, quantity));
        }

        RefreshItems();
    }

    private void RemoveItem()
    {
        if (itemsBox.SelectedIndex < 0)
            return;

        items.RemoveAt(itemsBox.SelectedIndex);

        RefreshItems();
    }

    private void RefreshItems()
    {
        itemsBox.Items.Clear();

        decimal total = 0;

        foreach (OrderLine item in items)
        {
            decimal amount =
                item.Product.Price * item.Quantity;

            total += amount;

            itemsBox.Items.Add(
                $"{item.Product.Name} — " +
                $"{item.Quantity} шт. — {amount:N2} ₽"
            );
        }

        totalLabel.Text = $"{total:N2} ₽";
    }

}
