from dbt_gcp_eval.sql_metrics import count_lines, measure


def test_simple_select():
    m = measure("SELECT category, SUM(sales) AS s\nFROM `p.c1_star.fct_sales`\nGROUP BY category")
    assert (m.line_count, m.join_count, m.cte_count, m.parse_error) == (3, 0, 0, None)


def test_joins_include_ctes_and_subqueries():
    sql = """
    WITH a AS (
      SELECT o.order_id FROM fct_orders o JOIN dim_date d ON d.date_key = o.date_key
    ),
    b AS (SELECT * FROM a)
    SELECT *
    FROM b
    LEFT JOIN (SELECT x.order_id FROM fct_lines x INNER JOIN dim_product p USING (product_id)) s USING (order_id)
    CROSS JOIN dim_x
    """
    m = measure(sql)
    assert m.join_count == 4
    assert m.cte_count == 2


def test_comma_and_unnest_joins_are_counted():
    m = measure("SELECT i.item_id FROM t e, UNNEST(items) AS i")
    assert m.join_count == 1


def test_line_count_skips_blank_and_comment_lines():
    sql = """-- 先頭のコメント
SELECT 1  -- 行末のコメントは数える

/* ブロック
   コメント */
# BigQuery の # コメント
FROM t
/* 1行 */ WHERE x = 1
"""
    assert count_lines(sql) == 3


def test_graph_expand_parses():
    m = measure("SELECT category, AGG(sales) FROM GRAPH_EXPAND('c1_star.g') GROUP BY category")
    assert m.parse_error is None and m.join_count == 0


def test_unparseable_sql_keeps_line_count():
    m = measure("SELECT *\nFROM GRAPH_TABLE(g MATCH (a:Person)-[e:Bought]->(p:Product) COLUMNS (a.id))")
    assert m.line_count == 2
    assert m.join_count is None and m.cte_count is None
    assert m.parse_error and m.parse_error.startswith("ParseError")


def test_multiple_statements():
    m = measure("DECLARE d DATE DEFAULT '2020-12-01';\nWITH a AS (SELECT 1 x) SELECT * FROM a JOIN a b USING (x);")
    assert (m.join_count, m.cte_count) == (1, 1)
