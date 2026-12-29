defmodule ElpaisRss.Article do
  @moduledoc """
  Retrieve the latest article
  """

  # Bot-protection pages come back as a sentence or two; real articles are far longer
  @min_article_length 500

  @doc "Fetch the first RSS entry's id and summarize the article text"
  def fetch do
    # Leave Accept-Encoding to Req: setting it here disables automatic decompression
    headers = [
      {"User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/146.0.0.0 Safari/537.36"},
      {"Accept", "application/rss+xml, application/xml, text/xml, */*"},
      {"Accept-Language", "en-US,en;q=0.9,es;q=0.8"},
      {"Cache-Control", "no-cache"},
      {"Pragma", "no-cache"}
    ]

    with {:ok, %{body: body}} <- Req.get(url(), headers: headers),
         {:ok, %{entries: [%{id: id} | _]}, _} <- FeederEx.parse(body),
         {:ok, %{body: html}} when is_binary(html) <- Req.get(id),
         title = Readability.title(html),
         article_text = html |> Readability.article(page_url: id) |> Readability.readable_text(),
         :ok <- validate(title, article_text) do
      translated_text = ElpaisRss.Translate.translate(article_text)
      %{title: title, text: compose_article_text(article_text, translated_text)}
    end
  end

  defp validate(title, text) when is_binary(title) and is_binary(text) do
    if String.length(text) >= @min_article_length do
      :ok
    else
      {:error, {:article_too_short, text}}
    end
  end

  defp validate(_title, _text), do: {:error, :article_missing_title_or_text}

  defp compose_article_text(article_text, nil), do: article_text <> unsubscribe_link()

  defp compose_article_text(_article_text, translated_text) do
    translated_text <> unsubscribe_link()
  end

  defp unsubscribe_link do
    ~S"""


    Unsubscribe: https://amazonaws.us13.list-manage.com/unsubscribe?u=93b41a1871734324d088abc68&id=208637560c
    """
  end

  defp url do
    Application.fetch_env!(:elpais_rss, :el_pais_rss_url)
  end
end
