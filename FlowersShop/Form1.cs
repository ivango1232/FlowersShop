using Npgsql;

namespace FlowersShop;

public partial class Form1 : Form
{
    private readonly TextBox loginBox = new();
    private readonly TextBox passwordBox = new();
    private readonly Button loginButton = new();

    public Form1()
    {
        InitializeComponent();

        SuspendLayout();

        AutoScaleMode = AutoScaleMode.None;

        Text = "FlowersShop — Авторизация";
        StartPosition = FormStartPosition.CenterScreen;
        FormBorderStyle = FormBorderStyle.Sizable;
        MaximizeBox = true;
        MinimizeBox = true;
        DoubleBuffered = true;

        BackColor = Color.FromArgb(243, 247, 243);

        Color green = Color.FromArgb(53, 102, 71);

        Rectangle screen =
            Screen.FromPoint(Cursor.Position).WorkingArea;

        float initialScale = Math.Min(
            DeviceDpi / 96f,
            Math.Min(
                screen.Width * 0.85f / 560,
                screen.Height * 0.85f / 600
            )
        );

        ClientSize = new Size(
            (int)(560 * initialScale),
            (int)(600 * initialScale)
        );

        MinimumSize = SizeFromClientSize(
            new Size(400, 440)
        );

        PictureBox logo = new()
        {
            BackColor = Color.Transparent,
            SizeMode = PictureBoxSizeMode.Zoom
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

            logo.Image = logoImage;

            logo.Disposed += (_, _) =>
                logoImage.Dispose();
        }

        Label title = new()
        {
            Text = "FlowersShop",
            ForeColor = green,
            TextAlign = ContentAlignment.MiddleCenter
        };

        Label subtitle = new()
        {
            Text = "Система управления сетью\nцветочных магазинов",
            ForeColor = Color.FromArgb(83, 98, 89),
            TextAlign = ContentAlignment.MiddleCenter
        };

        Label loginLabel = new()
        {
            Text = "Логин",
            ForeColor = Color.FromArgb(35, 45, 38),
            TextAlign = ContentAlignment.MiddleLeft
        };

        Label passwordLabel = new()
        {
            Text = "Пароль",
            ForeColor = Color.FromArgb(35, 45, 38),
            TextAlign = ContentAlignment.MiddleLeft
        };

        Panel loginPanel = new()
        {
            BackColor = Color.White,
            BorderStyle = BorderStyle.FixedSingle,
            TabIndex = 0,
            TabStop = false
        };

        Panel passwordPanel = new()
        {
            BackColor = Color.White,
            BorderStyle = BorderStyle.FixedSingle,
            TabIndex = 1,
            TabStop = false
        };

        loginBox.BorderStyle = BorderStyle.None;
        loginBox.BackColor = Color.White;
        loginBox.PlaceholderText = "Введите логин";
        loginBox.TabIndex = 0;

        passwordBox.BorderStyle = BorderStyle.None;
        passwordBox.BackColor = Color.White;
        passwordBox.PlaceholderText = "Введите пароль";
        passwordBox.UseSystemPasswordChar = true;
        passwordBox.TabIndex = 0;

        loginPanel.Controls.Add(loginBox);
        passwordPanel.Controls.Add(passwordBox);

        loginPanel.Click += (_, _) => loginBox.Focus();

        passwordPanel.Click += (_, _) =>
            passwordBox.Focus();

        loginButton.Text = "Войти";
        loginButton.BackColor = green;
        loginButton.ForeColor = Color.White;
        loginButton.FlatStyle = FlatStyle.Flat;
        loginButton.FlatAppearance.BorderSize = 0;
        loginButton.FlatAppearance.MouseOverBackColor =
            Color.FromArgb(65, 120, 83);

        loginButton.FlatAppearance.MouseDownBackColor =
            Color.FromArgb(42, 85, 58);

        loginButton.UseVisualStyleBackColor = false;
        loginButton.Cursor = Cursors.Hand;
        loginButton.TabIndex = 2;
        loginButton.Click += LoginButton_Click;

        Controls.AddRange(new Control[]
        {
            logo,
            title,
            subtitle,
            loginLabel,
            loginPanel,
            passwordLabel,
            passwordPanel,
            loginButton
        });

        AcceptButton = loginButton;

        Dictionary<Control, Font> fonts = new();

        void SetFont(
            Control control,
            float size,
            FontStyle style = FontStyle.Regular)
        {
            if (fonts.TryGetValue(
                    control, out Font? oldFont)
                && Math.Abs(oldFont.Size - size) < 0.1f
                && oldFont.Style == style)
            {
                return;
            }

            Font newFont = new(
                "Segoe UI",
                size,
                style,
                GraphicsUnit.Pixel
            );

            control.Font = newFont;
            fonts[control] = newFont;

            oldFont?.Dispose();
        }

        void UpdateLayout()
        {
            if (WindowState == FormWindowState.Minimized)
                return;

            float scale = Math.Min(
                ClientSize.Width / 560f,
                ClientSize.Height / 600f
            );

            if (scale <= 0)
                return;

            float offsetX =
                (ClientSize.Width - 560 * scale) / 2;

            float offsetY =
                (ClientSize.Height - 600 * scale) / 2;

            void Place(
                Control control,
                int x,
                int y,
                int width,
                int height)
            {
                control.SetBounds(
                    (int)(offsetX + x * scale),
                    (int)(offsetY + y * scale),
                    (int)(width * scale),
                    (int)(height * scale)
                );
            }

            void PlaceInput(
                Panel panel,
                TextBox input)
            {
                int padding = (int)(14 * scale);

                int inputHeight = input.PreferredHeight;

                input.SetBounds(
                    padding,
                    Math.Max(
                        0,
                        (panel.ClientSize.Height -
                         inputHeight) / 2
                    ),
                    Math.Max(
                        1,
                        panel.ClientSize.Width -
                        padding * 2
                    ),
                    inputHeight
                );
            }

            SuspendLayout();

            SetFont(title, 38 * scale, FontStyle.Bold);
            SetFont(subtitle, 18 * scale);

            SetFont(loginLabel, 19 * scale);
            SetFont(passwordLabel, 19 * scale);

            SetFont(loginBox, 23 * scale);
            SetFont(passwordBox, 23 * scale);

            SetFont(
                loginButton,
                22 * scale,
                FontStyle.Bold
            );

            Place(logo, 215, 15, 130, 120);

            Place(title, 25, 145, 510, 55);
            Place(subtitle, 25, 205, 510, 55);

            Place(loginLabel, 60, 275, 440, 28);
            Place(loginPanel, 60, 308, 440, 60);

            Place(passwordLabel, 60, 382, 440, 28);
            Place(passwordPanel, 60, 415, 440, 60);

            Place(loginButton, 60, 505, 440, 58);

            PlaceInput(loginPanel, loginBox);
            PlaceInput(passwordPanel, passwordBox);

            ResumeLayout(true);
        }

        ClientSizeChanged += (_, _) => UpdateLayout();

        Disposed += (_, _) =>
        {
            foreach (Font font in fonts.Values)
                font.Dispose();
        };

        ResumeLayout(true);

        UpdateLayout();

        Shown += (_, _) => loginBox.Focus();
    }

    private async void LoginButton_Click(
        object? sender,
        EventArgs e)
    {
        if (string.IsNullOrWhiteSpace(loginBox.Text) ||
            string.IsNullOrWhiteSpace(passwordBox.Text))
        {
            MessageBox.Show(
                "Введите логин и пароль.",
                "Авторизация",
                MessageBoxButtons.OK,
                MessageBoxIcon.Warning
            );

            return;
        }

        loginButton.Enabled = false;
        loginButton.Text = "Подключение...";

        try
        {
            var builder = new NpgsqlConnectionStringBuilder
            {
                Host = "127.0.0.1",
                Port = 5432,
                Database = "flowers_shop",
                Username = loginBox.Text.Trim(),
                Password = passwordBox.Text,
                Timeout = 5,
                Pooling = false
            };

            await using var connection =
                new NpgsqlConnection(builder.ConnectionString);

            await connection.OpenAsync();

            string sql = """
                select case
                    when pg_has_role(current_user, 'flower_admin', 'member')
                        then 'Администратор'
                    when pg_has_role(current_user, 'flower_analyst', 'member')
                        then 'Аналитик'
                    when pg_has_role(current_user, 'flower_manager', 'member')
                        then 'Менеджер'
                    when pg_has_role(current_user, 'flower_florist', 'member')
                        then 'Флорист'
                    when pg_has_role(current_user, 'flower_seller', 'member')
                        then 'Продавец'
                    when pg_has_role(current_user, 'flower_courier', 'member')
                        then 'Курьер'
                end
                where not exists (
                    select 1
                    from pg_roles
                    where rolname = current_user
                        and rolsuper
                );
                """;

            await using var command =
                new NpgsqlCommand(sql, connection);

            string? role =
                await command.ExecuteScalarAsync() as string;

            if (role == null)
            {
                MessageBox.Show(
                    "Доступ к приложению запрещён.",
                    "Авторизация",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Warning
                );

                return;
            }

            passwordBox.Clear();

            using var mainForm = new MainForm(
                connection,
                role,
                builder.Username ?? ""
            );

            Hide();

            try
            {
                mainForm.ShowDialog();
            }
            finally
            {
                Show();
            }
        }
        catch (PostgresException ex)
            when (ex.SqlState == "28P01")
        {
            MessageBox.Show(
                "Неверный логин или пароль.",
                "Ошибка авторизации",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error
            );
        }
        catch (Exception)
        {
            MessageBox.Show(
                "Не удалось подключиться к базе данных.",
                "Ошибка подключения",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error
            );
        }
        finally
        {
            passwordBox.Clear();
            loginButton.Enabled = true;
            loginButton.Text = "Войти";
        }
    }
}