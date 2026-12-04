defmodule Ecto.Adapters.ClickHouse.API do
  @moduledoc """
  Helpers for building Ecto queries for ClickHouse.
  """

  import Ecto.Query

  @doc """
  Builds an [`input(structure)`](https://clickhouse.com/docs/en/sql-reference/table-functions/input) that can be used in `Ecto.Query.from`

      from i in input(a: "Int16", b: :string)
      from i in input(Schema)

  """
  def input(schema) when is_list(schema) do
    structure =
      schema
      |> Enum.map(fn {name, type} ->
        type =
          case type do
            _ when is_binary(type) -> type
            _ -> Ch.Types.encode(type)
          end

        IO.iodata_to_binary([to_string(name), ?\s, type])
      end)
      |> Enum.join(", ")

    %Ecto.Query{from: %Ecto.Query.FromExpr{source: {:fragment, _ctx = [], fragment}} = from} =
      query = from(fragment("input(?)", identifier(^structure)))

    # TODO or maybe build query struct manually with a custom :fragment (like a custom op)
    #      which would be handled in connection.ex
    %{query | from: %{from | source: {:fragment, [input: schema], fragment}}}
  end

  def input(schema) when is_atom(schema) do
    query =
      schema.__schema__(:fields)
      |> Enum.map(fn field ->
        type = schema.__schema__(:type, field)
        type || raise "missing type for field " <> inspect(field)
        {field, Ecto.Adapters.ClickHouse.Schema.remap_type(type, schema, field)}
      end)
      |> input()

    # TODO
    # %{query | sources: {nil, schema}}
    query
  end

  @doc """
  Embeds a `Ch.ExternalTable` directly in an Ecto query.

  Works in `where` (`in` / `not in`), `from`, `join`, `dynamic`, subqueries, and CTEs.
  Pass the variable without `^` (just like `subquery/1`):

      import Ecto.Adapters.ClickHouse.API, only: [external_table: 1]

      ids = Ch.ExternalTable.values(:device_ids, "String", device_ids)
      from(t in Table, where: t.id in external_table(ids)) |> Repo.all()

      users = Ch.ExternalTable.new(:users, [id: "UInt64", name: "String"], [[1, "ann"], [2, "bob"]])
      from(t in Table, join: u in external_table(users), on: t.user_id == u.id, select: {t.id, u.name})

  `Ch.ExternalTable` also implements `Ecto.Queryable`, so it can be used directly in `from`
  and `subquery` (with an explicit `:select` clause):

      from(u in users, select: {u.id, u.name}) |> Repo.all()

  """
  defmacro external_table(table) do
    quote do
      fragment("?", ^unquote(__MODULE__).__external_table__!(unquote(table)))
    end
  end

  @doc false
  def __external_table__!(table) when is_struct(table, Ch.ExternalTable), do: table

  def __external_table__!(other) do
    raise ArgumentError, "expected a Ch.ExternalTable struct, got: #{inspect(other)}"
  end
end

defimpl Ecto.Queryable, for: Ch.ExternalTable do
  import Ecto.Query

  def to_query(table) do
    from(e in fragment("?", ^table))
  end
end
