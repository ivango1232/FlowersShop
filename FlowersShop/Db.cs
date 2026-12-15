using System.Data;
using Npgsql;
using NpgsqlTypes;

namespace FlowersShop;

internal static class Db
{
    internal static NpgsqlCommand Command(NpgsqlConnection connection, string sql,
        NpgsqlTransaction? transaction = null, params (string Name, object? Value)[] values)
    {
        NpgsqlCommand command = new(sql, connection, transaction) { CommandTimeout = 20 };
        foreach (var (name, value) in values)
        {
            if (value is null || value == DBNull.Value)
                command.Parameters.Add(new NpgsqlParameter(name, NpgsqlDbType.Unknown) { Value = DBNull.Value });
            else
                command.Parameters.AddWithValue(name, value);
        }
        return command;
    }

    internal static DataTable Query(NpgsqlConnection connection, string sql,
        params (string Name, object? Value)[] values)
    {
        using NpgsqlCommand command = Command(connection, sql, null, values);
        using NpgsqlDataReader reader = command.ExecuteReader();
        DataTable table = new();
        table.Load(reader);
        return table;
    }

    internal static int Execute(NpgsqlConnection connection, string sql,
        NpgsqlTransaction? transaction = null, params (string Name, object? Value)[] values)
    {
        using NpgsqlCommand command = Command(connection, sql, transaction, values);
        return command.ExecuteNonQuery();
    }

    internal static object? Scalar(NpgsqlConnection connection, string sql,
        NpgsqlTransaction? transaction = null, params (string Name, object? Value)[] values)
    {
        using NpgsqlCommand command = Command(connection, sql, transaction, values);
        return command.ExecuteScalar();
    }

    internal static string Error(Exception exception) => exception switch
    {
        PostgresException { SqlState: "42501" } => "Недостаточно прав для операции. Проверьте установку SQL-скриптов и роль пользователя.",
        PostgresException { SqlState: "42883" } => "Требуется установка серверных функций из папки Database владельцем БД.",
        PostgresException { SqlState: "23503" } => "Запись связана с другими данными. Удаление или изменение нарушит историю.",
        PostgresException { SqlState: "23505" } => "Такая запись уже существует.",
        PostgresException { SqlState: "23514" or "23502" or "22001" } => "Данные не соответствуют ограничениям базы. Проверьте обязательные поля и значения.",
        PostgresException { SqlState: "P0001" } postgres => postgres.MessageText,
        PostgresException => "База данных отклонила операцию. Проверьте данные и разрешения.",
        NpgsqlException => "Соединение с базой данных недоступно. Войдите повторно.",
        _ => exception.Message
    };
}

internal sealed record Choice(int Id, string Name)
{
    public override string ToString() => Name;
}
