defmodule Ecto.Adapters.ClickHouse.ExternalTableTest do
  use Ecto.Integration.Case, async: false

  import Ecto.Query
  import Ecto.Adapters.ClickHouse.API, only: [external_table: 1]

  alias Ecto.Integration.{Post, TestRepo}

  describe "SQL generation" do
    test "emits Identifier parameter and inline SQL" do
      ids = Ch.ExternalTable.values(:ids, "UInt64", [1, 2])
      other = Ch.ExternalTable.values(:other_ids, "UInt64", [3, 4])

      query =
        from(n in fragment("numbers(10)"),
          where: n.number in external_table(ids) or n.number in external_table(other),
          select: n.number
        )

      assert {sql, [^ids, ^other]} = TestRepo.to_sql(:all, query)

      assert sql ==
               ~s[SELECT f0."number" FROM numbers(10) AS f0 WHERE ((f0."number" IN {$0:Identifier}) OR (f0."number" IN {$1:Identifier}))]

      assert TestRepo.to_inline_sql(:all, query) ==
               ~s[SELECT f0."number" FROM numbers(10) AS f0 WHERE ((f0."number" IN "ids") OR (f0."number" IN "other_ids"))]
    end

    test "raises ArgumentError when non-ExternalTable is passed to external_table/1" do
      assert_raise ArgumentError, ~r/expected a Ch\.ExternalTable struct/, fn ->
        from(n in fragment("numbers(10)"),
          where: n.number in external_table([1, 2]),
          select: n.number
        )
      end
    end
  end

  describe "ClickHouse execution" do
    test "filters typed Ecto schema columns with WHERE IN" do
      TestRepo.insert_all(Post, [
        %{id: 1, title: "one", counter: 10},
        %{id: 2, title: "two", counter: 20},
        %{id: 3, title: "three", counter: 30}
      ])

      ids = Ch.ExternalTable.values(:post_ids, "Int64", Enum.to_list(1..2_000//2))

      assert TestRepo.all(
               from(p in Post,
                 where: p.id in external_table(ids),
                 select: {p.id, p.title},
                 order_by: p.id
               )
             ) == [{1, "one"}, {3, "three"}]

      titles = Ch.ExternalTable.values(:post_titles, "String", ["two"])

      assert TestRepo.all(
               from(p in Post,
                 where: p.title in external_table(titles),
                 select: p.counter
               )
             ) == [20]
    end

    test "filters with WHERE IN and NOT IN" do
      ids = Ch.ExternalTable.values(:ids, "UInt64", Enum.to_list(1..2_000//2))

      assert TestRepo.one!(
               from(n in fragment("numbers(2000)"),
                 where: n.number in external_table(ids) and n.number > ^100,
                 select: count()
               )
             ) == 950

      small = Ch.ExternalTable.values(:small, "UInt64", [1, 3])

      assert TestRepo.all(
               from(n in fragment("numbers(5)"),
                 where: n.number not in external_table(small),
                 select: n.number,
                 order_by: n.number
               )
             ) == [0, 2, 4]
    end

    test "supports empty external table" do
      empty = Ch.ExternalTable.values(:empty, "UInt64", [])

      assert TestRepo.all(
               from(n in fragment("numbers(5)"),
                 where: n.number in external_table(empty),
                 select: n.number
               )
             ) == []
    end

    test "supports tuple IN with multi-column external table" do
      pairs = Ch.ExternalTable.new(:pairs, [n: "UInt64", s: "String"], [[1, "1"], [3, "3"]])

      assert TestRepo.all(
               from(n in fragment("numbers(5)"),
                 where: fragment("(?, toString(?))", n.number, n.number) in external_table(pairs),
                 select: n.number,
                 order_by: n.number
               )
             ) == [1, 3]
    end

    test "reuses the same external table across multiple clauses" do
      ids = Ch.ExternalTable.values(:ids, "UInt64", [1, 3])

      assert TestRepo.all(
               from(n in fragment("numbers(10)"),
                 where:
                   n.number in external_table(ids) or
                     fragment("? - 5", n.number) in external_table(ids),
                 select: n.number,
                 order_by: n.number
               )
             ) == [1, 3, 6, 8]
    end

    test "works in JOIN, FROM, dynamic, and CTE" do
      users =
        Ch.ExternalTable.new(:users, [id: "UInt64", name: "String"], [[1, "ann"], [3, "bob"]])

      assert TestRepo.all(
               from(n in fragment("numbers(5)"),
                 join: u in external_table(users),
                 on: n.number == u.id,
                 select: {n.number, u.name},
                 order_by: n.number
               )
             ) == [{1, "ann"}, {3, "bob"}]

      assert TestRepo.all(
               from(u in external_table(users), select: {u.id, u.name}, order_by: u.id)
             ) == [{1, "ann"}, {3, "bob"}]

      dyn =
        dynamic(
          [n],
          n.number in external_table(Ch.ExternalTable.values(:evens, "UInt64", [2, 4]))
        )

      assert TestRepo.all(
               from(n in fragment("numbers(5)"),
                 where: ^dyn,
                 select: n.number,
                 order_by: n.number
               )
             ) == [2, 4]

      cte_query = from(u in external_table(users), select: %{id: u.id, name: u.name})

      assert TestRepo.all(
               from(c in "u_cte", select: {c.id, c.name}, order_by: c.id)
               |> with_cte("u_cte", as: ^cte_query)
             ) == [{1, "ann"}, {3, "bob"}]
    end

    test "works via Ecto.Queryable in FROM and subquery" do
      users =
        Ch.ExternalTable.new(:users, [id: "UInt64", name: "String"], [[1, "ann"], [3, "bob"]])

      assert TestRepo.all(from(u in users, select: {u.id, u.name}, order_by: u.id)) == [
               {1, "ann"},
               {3, "bob"}
             ]

      sub = from(u in users, select: u.id)

      assert TestRepo.all(
               from(n in fragment("numbers(5)"),
                 where: n.number in subquery(sub),
                 select: n.number,
                 order_by: n.number
               )
             ) == [1, 3]
    end

    test "works with Repo.query! and raw SQL" do
      ids = Ch.ExternalTable.values(:ids, "UInt64", [1, 2, 3])

      assert %{rows: [[1], [2], [3]]} =
               TestRepo.query!(
                 "SELECT number FROM numbers(5) WHERE number IN {$0:Identifier} ORDER BY number",
                 [ids]
               )
    end
  end
end
