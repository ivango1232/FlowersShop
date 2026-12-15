using System.Data;
using Npgsql;

namespace FlowersShop;

internal class EditDialog : Form
{
    private readonly TableLayoutPanel fields = new();
    private readonly FlowLayoutPanel actions = new();
    private readonly Panel scroll = new() { Dock = DockStyle.Fill, AutoScroll = true };
    internal Button SaveButton { get; }

    internal EditDialog(string title, int width = 700)
    {
        Text = "FlowersShop — " + title;
        Font = new Font("Segoe UI", 11F);
        BackColor = Color.FromArgb(243, 247, 243);
        StartPosition = FormStartPosition.CenterParent;
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(width, 660);
        MinimumSize = new Size(520, 420);
        fields.Dock = DockStyle.Top;
        fields.AutoSize = true;
        fields.ColumnCount = 2;
        fields.Padding = new Padding(16);
        fields.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 35));
        fields.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 65));
        scroll.Controls.Add(fields);
        actions.Dock = DockStyle.Bottom;
        actions.AutoSize = true;
        actions.Padding = new Padding(12);
        SaveButton = Ui.Button("Сохранить", () => { });
        Button cancel = Ui.Button("Отмена", () => { });
        cancel.DialogResult = DialogResult.Cancel;
        actions.Controls.AddRange([SaveButton, cancel]);
        CancelButton = cancel;
        Controls.Add(scroll);
        Controls.Add(actions);
    }

    internal EditDialog(string title, Control content, Form owner, Size initialSize, Size minimumSize) : this(title)
    {
        AutoScaleDimensions = new SizeF(96F, 96F);
        MinimumSize = Size.Empty;
        scroll.AutoScroll = false;
        fields.Dispose();
        scroll.Controls.Add(content);

        static Size Fit(Size logical, int dpi, Size available) => new(
            Math.Min((int)Math.Round(logical.Width * dpi / 96d), available.Width),
            Math.Min((int)Math.Round(logical.Height * dpi / 96d), available.Height));

        Load += (_, _) =>
        {
            Rectangle area = Screen.FromControl(owner).WorkingArea;
            MinimumSize = Fit(minimumSize, owner.DeviceDpi, area.Size);
            Size = Fit(initialSize, owner.DeviceDpi, area.Size);
            Location = new Point(
                Math.Clamp(owner.Left + (owner.Width - Width) / 2, area.Left, area.Right - Width),
                Math.Clamp(owner.Top + (owner.Height - Height) / 2, area.Top, area.Bottom - Height));
        };
        DpiChanged += (_, e) => BeginInvoke(() =>
        {
            Rectangle area = Screen.FromRectangle(e.SuggestedRectangle).WorkingArea;
            MinimumSize = Fit(minimumSize, DeviceDpi, area.Size);
        });
    }

    internal T Field<T>(string name, T control) where T : Control
    {
        int row = fields.RowCount++;
        fields.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        Label label = new() { Text = name, AutoSize = true, Anchor = AnchorStyles.Left, Margin = new Padding(4, 10, 4, 10) };
        control.Dock = DockStyle.Fill;
        control.Margin = new Padding(4, 8, 4, 8);
        fields.Controls.Add(label, 0, row);
        fields.Controls.Add(control, 1, row);
        return control;
    }

    internal TextBox TextField(string label, string value = "", int limit = 250) =>
        Field(label, new TextBox { Text = value, MaxLength = limit });

    internal NumericUpDown Number(string label, decimal value = 0, decimal minimum = 0,
        decimal maximum = 100000000, int decimals = 2) => Field(label, new NumericUpDown
        { Minimum = minimum, Maximum = maximum, DecimalPlaces = decimals, Value = Math.Clamp(value, minimum, maximum), ThousandsSeparator = true });

    internal DateTimePicker Date(string label, DateTime? value = null, bool optional = false, bool time = false) =>
        Field(label, new DateTimePicker
        {
            Value = value ?? DateTime.Now, Format = DateTimePickerFormat.Custom,
            CustomFormat = time ? "dd.MM.yyyy HH:mm" : "dd.MM.yyyy", ShowCheckBox = optional, Checked = value.HasValue || !optional
        });

    internal ComboBox Select(string label, IEnumerable<Choice> choices, int? selected = null)
    {
        ComboBox box = Field(label, new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, DropDownWidth = 550 });
        foreach (Choice choice in choices) box.Items.Add(choice);
        if (box.Items.Count > 0) box.SelectedIndex = 0;
        if (selected.HasValue)
            foreach (Choice choice in box.Items)
                if (choice.Id == selected.Value) box.SelectedItem = choice;
        return box;
    }

    internal void Save(Action action)
    {
        SaveButton.Click += (_, _) =>
        {
            SaveButton.Enabled = false;
            try
            {
                ValidateChildren();
                action();
                DialogResult = DialogResult.OK;
                Close();
            }
            catch (Exception ex) { Ui.Error(this, ex); }
            finally { if (!IsDisposed) SaveButton.Enabled = true; }
        };
    }
}

internal static class Ui
{
    internal static Button Button(string text, Action action)
    {
        Button button = new()
        {
            Text = text, AutoSize = true, MinimumSize = new Size(130, 42), Padding = new Padding(10, 5, 10, 5),
            BackColor = Color.FromArgb(53, 102, 71), ForeColor = Color.White, FlatStyle = FlatStyle.Flat,
            UseVisualStyleBackColor = false, Cursor = Cursors.Hand, Margin = new Padding(4)
        };
        button.FlatAppearance.BorderSize = 0;
        button.Click += (_, _) => action();
        return button;
    }

    internal static void Error(IWin32Window owner, Exception ex) => MessageBox.Show(owner, Db.Error(ex), "FlowersShop", MessageBoxButtons.OK, MessageBoxIcon.Warning);

    internal static int Id(ComboBox box) => box.SelectedItem is Choice choice ? choice.Id : throw new InvalidOperationException("Выберите значение: " + box.AccessibleName);

    internal static List<Choice> Choices(NpgsqlConnection connection, string sql, params (string Name, object? Value)[] parameters) =>
        Db.Query(connection, sql, parameters).AsEnumerable().Select(r => new Choice(Convert.ToInt32(r[0]), Convert.ToString(r[1]) ?? "")).ToList();

    internal static string Required(TextBox box, string label)
    {
        string value = box.Text.Trim();
        if (value.Length == 0) throw new InvalidOperationException("Заполните поле «" + label + "».");
        return value;
    }

    internal static string Phone(TextBox box)
    {
        string phone = Required(box, "Телефон");
        if (phone.Count(char.IsDigit) is < 7 or > 15 || phone.Any(c => !char.IsDigit(c) && !"+()- ".Contains(c)))
            throw new InvalidOperationException("Проверьте номер телефона.");
        return phone;
    }

    internal static string? Optional(TextBox box) => string.IsNullOrWhiteSpace(box.Text) ? null : box.Text.Trim();

    internal static string? Email(TextBox box)
    {
        string? email = Optional(box);
        if (email is not null && (!System.Net.Mail.MailAddress.TryCreate(email, out var address) || address.Address != email))
            throw new InvalidOperationException("Проверьте электронную почту.");
        return email;
    }

    internal static DataGridView Grid(DataTable table)
    {
        DataGridView grid = new()
        {
            Dock = DockStyle.Fill, AutoGenerateColumns = false, ReadOnly = true, MultiSelect = false,
            AllowUserToAddRows = false, AllowUserToDeleteRows = false, RowHeadersVisible = false,
            BackgroundColor = Color.White, BorderStyle = BorderStyle.None,
            AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.AllCells,
            AutoSizeRowsMode = DataGridViewAutoSizeRowsMode.AllCells,
            SelectionMode = DataGridViewSelectionMode.FullRowSelect, EnableHeadersVisualStyles = false
        };
        grid.ColumnHeadersDefaultCellStyle.BackColor = Color.FromArgb(53, 102, 71);
        grid.ColumnHeadersDefaultCellStyle.ForeColor = Color.White;
        grid.DefaultCellStyle.SelectionBackColor = Color.FromArgb(210, 230, 216);
        grid.DefaultCellStyle.SelectionForeColor = Color.Black;
        grid.DefaultCellStyle.NullValue = "—";
        foreach (DataColumn column in table.Columns)
        {
            DataGridViewTextBoxColumn viewColumn = new()
            {
                Name = column.ColumnName, HeaderText = column.ColumnName, DataPropertyName = column.ColumnName,
                Visible = !column.ColumnName.StartsWith('_'), MinimumWidth = 85
            };
            if (column.DataType == typeof(DateTime)) viewColumn.DefaultCellStyle.Format = "dd.MM.yyyy HH:mm";
            if (column.DataType == typeof(decimal)) viewColumn.DefaultCellStyle.Format = "N2";
            grid.Columns.Add(viewColumn);
        }
        grid.DataSource = table;
        void SizeColumns()
        {
            if (!grid.IsDisposed && grid.Columns.Count > 0 && grid.AutoSizeColumnsMode != DataGridViewAutoSizeColumnsMode.Fill)
                grid.AutoResizeColumns(DataGridViewAutoSizeColumnsMode.AllCells);
        }
        grid.FontChanged += (_, _) => SizeColumns();
        grid.DpiChangedAfterParent += (_, _) => SizeColumns();
        grid.VisibleChanged += (_, _) => { if (grid.Visible) SizeColumns(); };
        grid.CellFormatting += (_, e) =>
        {
            if (e.Value is DateTime date && date.Kind == DateTimeKind.Utc) e.Value = date.ToLocalTime();
            if (e.Value is bool flag) { e.Value = flag ? "Да" : "Нет"; e.FormattingApplied = true; }
        };
        return grid;
    }

    internal static DataRow Selected(DataGridView grid) => grid.CurrentRow?.DataBoundItem is DataRowView view
        ? view.Row : throw new InvalidOperationException("Выберите строку таблицы.");
}
