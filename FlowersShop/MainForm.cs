using System.Data;
using Npgsql;

namespace FlowersShop;

public partial class MainForm : Form
{
    private readonly NpgsqlConnection connection;
    private readonly string role;
    private readonly string username;

    private readonly Panel content = new();
    private readonly Panel menuPanel = new();

    private readonly Color green = Color.FromArgb(53, 102, 71);
    private readonly Color darkGreen = Color.FromArgb(40, 78, 56);
    private readonly Color background = Color.FromArgb(243, 247, 243);

    public MainForm(
        NpgsqlConnection connection,
        string role,
        string username)
    {
        this.connection = connection;
        this.role = role;
        this.username = username;


        SuspendLayout();

        Text = "FlowersShop — Главное окно";
        StartPosition = FormStartPosition.CenterScreen;
        WindowState = FormWindowState.Maximized;
        MinimumSize = new Size(900, 600);
        AutoScaleMode = AutoScaleMode.Dpi;
        AutoScaleDimensions = new SizeF(96F, 96F);
        BackColor = background;
        Font = new Font("Segoe UI", 11F);
        DoubleBuffered = true;

        TableLayoutPanel root = new()
        {
            Dock = DockStyle.Fill,
            ColumnCount = 1,
            RowCount = 2,
            Margin = new Padding(0),
            Padding = new Padding(0)
        };

        root.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100F));
        root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        root.RowStyles.Add(new RowStyle(SizeType.Percent, 100F));

        root.Controls.Add(BuildHeader(), 0, 0);
        root.Controls.Add(BuildBody(), 0, 1);

        Controls.Add(root);

        Load += (_, _) => FitMinimumSize();
        DpiChanged += (_, _) => BeginInvoke(FitMinimumSize);
        Shown += (_, _) => ShowHome();

        ResumeLayout(true);
    }

    private void FitMinimumSize()
    {
        Size area = Screen.FromControl(this).WorkingArea.Size;
        MinimumSize = new Size(Math.Min(LogicalToDeviceUnits(900), area.Width),
            Math.Min(LogicalToDeviceUnits(600), area.Height));
    }

    private Control BuildHeader()
    {
        TableLayoutPanel header = new()
        {
            Dock = DockStyle.Fill,
            AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink,
            MinimumSize = new Size(0, 110),
            ColumnCount = 4,
            RowCount = 1,
            BackColor = darkGreen,
            Margin = new Padding(0),
            Padding = new Padding(20, 16, 20, 16)
        };

        header.ColumnStyles.Add(
            new ColumnStyle(SizeType.AutoSize));

        header.ColumnStyles.Add(
            new ColumnStyle(SizeType.AutoSize));

        header.ColumnStyles.Add(
            new ColumnStyle(SizeType.Percent, 100F));

        header.ColumnStyles.Add(
            new ColumnStyle(SizeType.AutoSize));

        header.RowStyles.Add(
            new RowStyle(SizeType.AutoSize));

        PictureBox logoBox = new()
        {
            Size = new Size(64, 64),
            SizeMode = PictureBoxSizeMode.Zoom,
            BackColor = Color.Transparent,
            Anchor = AnchorStyles.None,
            Margin = new Padding(0, 0, 16, 0)
        };

        string logoPath = Path.Combine(
            AppContext.BaseDirectory,
            "Assets",
            "flower_for_fs.png"
        );

        if (File.Exists(logoPath))
        {
            using Image source = Image.FromFile(logoPath);
            Image logoImage = new Bitmap(source);
            logoBox.Image = logoImage;
            logoBox.Disposed += (_, _) => logoImage.Dispose();
        }

        Label appTitleLabel = new()
        {
            Text = "FlowersShop",
            AutoSize = true,
            Font = new Font("Segoe UI", 22F, FontStyle.Bold),
            ForeColor = Color.White,
            Anchor = AnchorStyles.Left,
            Margin = new Padding(0)
        };

        Label roleLabel = new()
        {
            Text = role,
            AutoSize = true,
            Font = new Font("Segoe UI", 16F, FontStyle.Bold),
            ForeColor = Color.White,
            TextAlign = ContentAlignment.MiddleRight,
            Anchor = AnchorStyles.Right,
            Margin = new Padding(0, 0, 10, 0)
        };

        header.Controls.Add(logoBox, 0, 0);
        header.Controls.Add(appTitleLabel, 1, 0);
        header.Controls.Add(roleLabel, 3, 0);

        return header;
    }

    private Control BuildBody()
    {
        TableLayoutPanel body = new()
        {
            Dock = DockStyle.Fill,
            ColumnCount = 2,
            RowCount = 1,
            Margin = new Padding(0),
            Padding = new Padding(0)
        };

        body.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 255F));
        body.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100F));
        body.RowStyles.Add(new RowStyle(SizeType.Percent, 100F));

        Panel sidebar = new()
        {
            Dock = DockStyle.Fill,
            BackColor = green,
            Margin = new Padding(0),
            Padding = new Padding(12, 8, 12, 8)
        };

        menuPanel.Dock = DockStyle.Fill;
        menuPanel.BackColor = green;
        menuPanel.Margin = new Padding(0);
        menuPanel.SizeChanged += (_, _) => LayoutMenuButtons();
        menuPanel.FontChanged += (_, _) => LayoutMenuButtons();
        menuPanel.DpiChangedAfterParent += (_, _) => LayoutMenuButtons();

        AddMenuButton("Главная", ShowHome);
        if (role != "Курьер") AddMenuButton("Заказы", () => Run(() => ShowOrders("Заказы")));

        string[] sections = role switch
        {
            "Администратор" => new[]
            {
                "Ассортимент",
                "Склад",
                "Сотрудники",
                "Клиенты",
                "Магазины",
                "Поставщики",
                "Закупки",
                "Задания",
                "Доставки",
                "Отчёты",
                "Пользователи"
            },
            "Аналитик" => new[]
            {
                "Отчёты"
            },
            "Менеджер" => new[]
            {
                "Ассортимент",
                "Склад",
                "Клиенты",
                "Закупки",
                "Доставки"
            },
            "Флорист" => new[]
            {
                "Задания",
                "Ассортимент",
                "Склад",
                "Закупки"
            },
            "Продавец" => new[]
            {
                "Ассортимент",
                "Клиенты"
            },
            "Курьер" => new[]
            {
                "Доставки"
            },
            _ => Array.Empty<string>()
        };

        foreach (string section in sections)
        {
            AddMenuButton(section, () => ShowSection(section));
        }

        TableLayoutPanel sidebarLayout = new()
        {
            Dock = DockStyle.Fill,
            ColumnCount = 1,
            RowCount = 2,
            BackColor = green,
            Margin = new Padding(0)
        };

        sidebarLayout.ColumnStyles.Add(
            new ColumnStyle(SizeType.Percent, 100F));

        sidebarLayout.RowStyles.Add(
            new RowStyle(SizeType.Percent, 100F));

        sidebarLayout.RowStyles.Add(
            new RowStyle(SizeType.AutoSize));

        Button logoutButton = new()
        {
            Text = "Выйти",
            AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink,
            MinimumSize = new Size(130, 36),
            Anchor = AnchorStyles.Left,
            Margin = new Padding(0, 6, 0, 0),
            Padding = new Padding(12, 4, 12, 4),
            Font = new Font("Segoe UI", 12F, FontStyle.Bold),
            BackColor = darkGreen,
            ForeColor = Color.White,
            FlatStyle = FlatStyle.Flat,
            Cursor = Cursors.Hand,
            UseVisualStyleBackColor = false
        };

        logoutButton.FlatAppearance.BorderSize = 0;
        logoutButton.FlatAppearance.MouseOverBackColor =
            Color.FromArgb(30, 62, 44);

        logoutButton.FlatAppearance.MouseDownBackColor =
            Color.FromArgb(25, 52, 37);

        logoutButton.Click += (_, _) => Close();

        sidebarLayout.Controls.Add(menuPanel, 0, 0);
        sidebarLayout.Controls.Add(logoutButton, 0, 1);

        sidebar.Controls.Add(sidebarLayout);

        content.Dock = DockStyle.Fill;
        content.BackColor = background;
        content.Padding = new Padding(18);

        body.Controls.Add(sidebar, 0, 0);
        body.Controls.Add(content, 1, 0);

        return body;
    }

    private void LayoutMenuButtons()
    {
        int count = menuPanel.Controls.Count;
        if (count == 0) return;

        int availableHeight = menuPanel.ClientSize.Height;
        int textHeight = TextRenderer.MeasureText("Ассортимент", menuPanel.Font, Size.Empty,
            TextFormatFlags.NoPadding | TextFormatFlags.SingleLine).Height;
        int minimumHeight = textHeight + LogicalToDeviceUnits(2);
        int gap = Math.Min(LogicalToDeviceUnits(3),
            Math.Max(0, (availableHeight - count * minimumHeight) / Math.Max(1, count - 1)));
        int buttonHeight = Math.Min(LogicalToDeviceUnits(34), (availableHeight - gap * (count - 1)) / count);

        for (int index = 0; index < count; index++)
            menuPanel.Controls[index].SetBounds(0, index * (buttonHeight + gap), menuPanel.ClientSize.Width, buttonHeight);
    }

    private void AddMenuButton(string text, Action action)
    {
        Button button = new()
        {
            Text = text,
            Margin = new Padding(0),
            BackColor = green,
            ForeColor = Color.White,
            FlatStyle = FlatStyle.Flat,
            TextAlign = ContentAlignment.MiddleLeft,
            Padding = new Padding(12, 0, 0, 0),
            Cursor = Cursors.Hand
        };

        button.FlatAppearance.BorderSize = 0;
        button.FlatAppearance.MouseOverBackColor = darkGreen;
        button.FlatAppearance.MouseDownBackColor = darkGreen;
        button.Click += (_, _) => Run(action);

        menuPanel.Controls.Add(button);
    }

    private Image? LoadLogo()
    {
        string pngPath = Path.Combine(AppContext.BaseDirectory, "Assets", "flower_for_fs.png");
        string jpgPath = Path.Combine(AppContext.BaseDirectory, "Assets", "flower_for_fs.jpg");

        if (File.Exists(pngPath))
            return Image.FromFile(pngPath);

        if (File.Exists(jpgPath))
            return Image.FromFile(jpgPath);

        return null;
    }

    private void ClearContent()
    {
        while (content.Controls.Count > 0)
        {
            content.Controls[0].Dispose();
        }
    }

    private void ShowSection(string section)
    {
        Run(() =>
        {
            switch (section)
            {
                case "Ассортимент": ShowAssortment(); break;
                case "Склад": ShowStock(); break;
                case "Заказы": ShowOrders("Заказы"); break;
                case "Закупки": ShowPurchases(); break;
                case "Задания": ShowAssignments(); break;
                case "Доставки": ShowDeliveries(); break;
                case "Отчёты": ShowReports(); break;
                case "Пользователи": ShowUsers(); break;
                default: ShowDirectory(section); break;
            }
        });
    }
    private void ShowHome()
    {
        ClearContent();

        try
        {
            bool isAdmin = role == "Администратор";

            string sql = isAdmin ? """
            select
                count(*),
                count(*) filter (where status = 'ready'),
                count(*) filter (where status = 'delivered'),
                coalesce(sum(total_amount), 0)
            from public.order_totals;
            """ : """
            select
                count(*),
                count(*) filter (where status = 'ready'),
                count(*) filter (where status = 'delivered'),
                null::numeric
            from public.orders;
            """;

            long total;
            long ready;
            long delivered;
            decimal amount;

            using (NpgsqlCommand command = new(sql, connection))
            {
                command.CommandTimeout = 5;

                using NpgsqlDataReader reader =
                    command.ExecuteReader();

                reader.Read();

                total = reader.GetInt64(0);
                ready = reader.GetInt64(1);
                delivered = reader.GetInt64(2);

                amount = reader.IsDBNull(3)
                    ? 0
                    : reader.GetDecimal(3);
            }

            TableLayoutPanel dashboard = new()
            {
                Dock = DockStyle.Top,
                AutoSize = true,
                ColumnCount = 1,
                RowCount = 3,
                Margin = new Padding(0)
            };

            dashboard.ColumnStyles.Add(
                new ColumnStyle(SizeType.Percent, 100F));

            Label title = new()
            {
                Text = "Главная",
                AutoSize = true,
                Font = new Font("Segoe UI", 26F, FontStyle.Bold),
                ForeColor = green,
                Margin = new Padding(8, 8, 8, 12)
            };

            Label welcome = new()
            {
                Text = "Добро пожаловать в FlowersShop!",
                AutoSize = true,
                Font = new Font("Segoe UI", 14F),
                ForeColor = Color.FromArgb(83, 98, 89),
                Margin = new Padding(8, 0, 8, 20)
            };

            TableLayoutPanel cards = new()
            {
                Dock = DockStyle.Fill,
                AutoSize = true,
                ColumnCount = 2,
                RowCount = 2,
                Margin = new Padding(0)
            };

            cards.ColumnStyles.Add(
                new ColumnStyle(SizeType.Percent, 50F));

            cards.ColumnStyles.Add(
                new ColumnStyle(SizeType.Percent, 50F));

            cards.RowStyles.Add(
                new RowStyle(SizeType.AutoSize));

            cards.RowStyles.Add(
                new RowStyle(SizeType.AutoSize));

            Control CreateCard(string name, string value)
            {
                TableLayoutPanel card = new()
                {
                    Dock = DockStyle.Fill,
                    AutoSize = true,
                    ColumnCount = 1,
                    RowCount = 2,
                    BackColor = Color.White,
                    Padding = new Padding(20),
                    Margin = new Padding(8),
                    MinimumSize = new Size(0, 130)
                };

                card.ColumnStyles.Add(
                    new ColumnStyle(SizeType.Percent, 100F));

                card.RowStyles.Add(
                    new RowStyle(SizeType.AutoSize));

                card.RowStyles.Add(
                    new RowStyle(SizeType.AutoSize));

                Label nameLabel = new()
                {
                    Text = name,
                    AutoSize = true,
                    Font = new Font("Segoe UI", 13F),
                    ForeColor = Color.FromArgb(83, 98, 89),
                    Margin = new Padding(0, 0, 0, 12)
                };

                Label valueLabel = new()
                {
                    Text = value,
                    AutoSize = true,
                    Font = new Font("Segoe UI", 30F, FontStyle.Bold),
                    ForeColor = green,
                    Margin = new Padding(0)
                };

                card.Controls.Add(nameLabel, 0, 0);
                card.Controls.Add(valueLabel, 0, 1);

                return card;
            }

            cards.Controls.Add(
                CreateCard("Всего заказов", total.ToString()),
                0, 0);

            cards.Controls.Add(
                CreateCard("Готовые заказы", ready.ToString()),
                1, 0);

            cards.Controls.Add(
                CreateCard("Доставленные заказы", delivered.ToString()),
                0, 1);

            if (isAdmin)
            {
                cards.Controls.Add(
                    CreateCard(
                        "Общая стоимость заказов",
                        amount.ToString(
                            "N2",
                            System.Globalization.CultureInfo
                                .GetCultureInfo("ru-RU")
                        ) + " ₽"
                    ),
                    1, 1);
            }
            else
            {
                cards.Controls.Add(
                    CreateCard(
                        "Другие заказы",
                        (total - ready - delivered).ToString()
                    ),
                    1, 1);
            }

            dashboard.Controls.Add(title, 0, 0);
            dashboard.Controls.Add(welcome, 0, 1);
            dashboard.Controls.Add(cards, 0, 2);

            content.Controls.Add(dashboard);
        }
        catch (Exception ex)
        {
            MessageBox.Show(
                ex.Message,
                "Ошибка загрузки главной страницы",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error
            );
        }
    }

    private void ShowAssortment()
    {
        ClearContent();

        try
        {
            string sql = """
            select
                a.store_product_id as "_id",
                a.product_name as "Букет",
                case p.category when 'bouquet' then 'Букет' when 'composition' then 'Композиция' else p.category end as "Категория",
                p.assembly_time_minutes as "Время сборки, мин.",
                concat_ws(', ', c.city_name, s.address) as "Магазин",
                a.price as "Цена, руб.",
                case
                    when a.is_available then 'В наличии'
                    else 'Нет в наличии'
                end as "Наличие"
            from public.stores s
            join public.cities c
                on s.city_id = c.city_id
            cross join lateral
                public.get_store_product_availability(s.store_id) a
            join public.store_products sp on sp.store_product_id=a.store_product_id
            join public.products p on p.product_id=sp.product_id
            order by c.city_name, s.address, a.product_name;
            """;

            DataTable table = new();

            using (NpgsqlCommand command = new(sql, connection))
            {
                using NpgsqlDataReader reader =
                    command.ExecuteReader();

                table.Load(reader);
            }

            Label title = new()
            {
                Text = "Ассортимент",
                Dock = DockStyle.Top,
                AutoSize = true,
                Font = new Font("Segoe UI", 24F, FontStyle.Bold),
                ForeColor = green,
                Padding = new Padding(0, 0, 0, 15)
            };

            ComboBox storeFilter = new()
            {
                Width = 370,
                DropDownStyle = ComboBoxStyle.DropDownList
            };

            storeFilter.Items.Add("Все магазины");

            foreach (DataRow row in table.Rows)
            {
                string store = row["Магазин"].ToString() ?? "";

                if (!storeFilter.Items.Contains(store))
                    storeFilter.Items.Add(store);
            }

            storeFilter.SelectedIndex = 0;

            TextBox nameFilter = new()
            {
                Width = 250,
                PlaceholderText = "Название букета"
            };

            ComboBox availabilityFilter = new()
            {
                Width = 200,
                DropDownStyle = ComboBoxStyle.DropDownList
            };

            availabilityFilter.Items.AddRange(new object[]
            {
            "Все товары",
            "В наличии",
            "Нет в наличии"
            });

            availabilityFilter.SelectedIndex = 0;

            Button CreateFilterButton(string text)
            {
                Button button = new()
                {
                    Text = text,
                    AutoSize = true,
                    MinimumSize = new Size(140, 42),
                    Padding = new Padding(10),
                    BackColor = green,
                    ForeColor = Color.White,
                    FlatStyle = FlatStyle.Flat,
                    Cursor = Cursors.Hand,
                    UseVisualStyleBackColor = false
                };

                button.FlatAppearance.BorderSize = 0;
                button.FlatAppearance.MouseOverBackColor = darkGreen;

                return button;
            }

            Button applyButton =
                CreateFilterButton("Применить");

            Button resetButton =
                CreateFilterButton("Сбросить");

            FlowLayoutPanel filters = new()
            {
                Dock = DockStyle.Top,
                AutoSize = true,
                WrapContents = true,
                Padding = new Padding(0, 5, 0, 15)
            };

            filters.Controls.Add(storeFilter);
            filters.Controls.Add(nameFilter);
            filters.Controls.Add(availabilityFilter);
            filters.Controls.Add(applyButton);
            filters.Controls.Add(resetButton);

            Label summary = new()
            {
                AutoSize = true,
                Dock = DockStyle.Top,
                Padding = new Padding(0, 5, 0, 15)
            };

            DataGridView grid = new()
            {
                Dock = DockStyle.Fill,
                ReadOnly = true,
                AllowUserToAddRows = false,
                AllowUserToDeleteRows = false,
                AutoSizeColumnsMode =
                    DataGridViewAutoSizeColumnsMode.Fill,
                AutoSizeRowsMode =
                    DataGridViewAutoSizeRowsMode.AllCells,
                BackgroundColor = Color.White,
                BorderStyle = BorderStyle.None,
                RowHeadersVisible = false,
                SelectionMode =
                    DataGridViewSelectionMode.FullRowSelect,
                EnableHeadersVisualStyles = false
            };

            grid.ColumnHeadersDefaultCellStyle.BackColor = green;
            grid.ColumnHeadersDefaultCellStyle.ForeColor = Color.White;

            grid.ColumnHeadersDefaultCellStyle.Font =
                new Font("Segoe UI", 11F, FontStyle.Bold);

            grid.DefaultCellStyle.SelectionBackColor =
                Color.FromArgb(210, 230, 216);

            grid.DefaultCellStyle.SelectionForeColor =
                Color.Black;

            void ApplyFilters()
            {
                DataTable result = table.Clone();

                foreach (DataRow row in table.Rows)
                {
                    string store = row["Магазин"].ToString() ?? "";
                    string name = row["Букет"].ToString() ?? "";
                    string availability = row["Наличие"].ToString() ?? "";

                    bool storeMatches =
                        storeFilter.SelectedIndex == 0 ||
                        store == storeFilter.Text;

                    bool nameMatches =
                        name.Contains(
                            nameFilter.Text.Trim(),
                            StringComparison.OrdinalIgnoreCase
                        );

                    bool availabilityMatches =
                        availabilityFilter.SelectedIndex == 0 ||
                        availability == availabilityFilter.Text;

                    if (storeMatches &&
                        nameMatches &&
                        availabilityMatches)
                    {
                        result.ImportRow(row);
                    }
                }

                grid.DataSource = result;
                if (grid.Columns["_id"] is DataGridViewColumn idColumn) idColumn.Visible = false;

                summary.Text =
                    $"Найдено товаров: {result.Rows.Count}";
            }

            if (IsAdmin)
            {
                filters.Controls.Add(Ui.Button("Добавить", () => Run(() => EditProduct(null))));
                filters.Controls.Add(Ui.Button("Редактировать", () => Run(() => EditProduct(Convert.ToInt32(Ui.Selected(grid)["_id"])))));
            }
            applyButton.Click += (_, _) => ApplyFilters();

            resetButton.Click += (_, _) =>
            {
                storeFilter.SelectedIndex = 0;
                nameFilter.Clear();
                availabilityFilter.SelectedIndex = 0;

                ApplyFilters();
            };

            content.Controls.Add(grid);
            content.Controls.Add(summary);
            content.Controls.Add(filters);
            content.Controls.Add(title);

            ApplyFilters();
        }
        catch (Exception ex)
        {
            MessageBox.Show(
                ex.Message,
                "Ошибка загрузки ассортимента",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error
            );
        }
    }

}
