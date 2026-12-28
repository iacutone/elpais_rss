defmodule ElpaisRss.ArticleTest do
  use ExUnit.Case, async: true

  alias ElpaisRss.Article

  defp feed(items) do
    ~s(<?xml version="1.0" encoding="utf-8"?><rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/"><channel>#{items}</channel></rss>)
  end

  test "excerpt/1 returns the first item's paragraphs without the read-more link" do
    escaped =
      "&lt;img src=\"a.jpg\"&gt;&lt;p&gt;El &lt;b&gt;niño&lt;/b&gt; “lee”.&lt;/p&gt;&lt;p&gt;Otro párrafo.&lt;/p&gt;" <>
        "&lt;p&gt;&lt;a href=\"x\"&gt;Seguir leyendo&lt;/a&gt;&lt;/p&gt;"

    body =
      feed(
        "<item><content:encoded>#{escaped}</content:encoded></item>" <>
          "<item><content:encoded>&lt;p&gt;Segundo&lt;/p&gt;</content:encoded></item>"
      )

    assert Article.excerpt(body) == "El niño “lee”.\n\nOtro párrafo."
  end

  test "excerpt/1 reads CDATA" do
    body = feed("<item><content:encoded><![CDATA[<p>¿Qué tal?</p>]]></content:encoded></item>")
    assert Article.excerpt(body) == "¿Qué tal?"
  end

  test "excerpt/1 is empty when the first item has no content" do
    body = feed("<item><title>a</title></item><item><content:encoded>&lt;p&gt;b&lt;/p&gt;</content:encoded></item>")
    assert Article.excerpt(body) == ""
  end
end
