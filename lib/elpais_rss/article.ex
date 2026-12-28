defmodule ElpaisRss.Article do
  @moduledoc """
  Retrieve the latest article
  """

  # Bot-protection pages come back as a sentence or two; real articles are far longer
  @min_article_length 500

  @doc """
  Fetch the first RSS entry and its article text.

  Falls back to the excerpt in the feed when the article page is blocked.
  """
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
         {:ok, %{entries: [entry | _]}, _} <- FeederEx.parse(body),
         {:ok, title, article_text} <- full_article(entry, body) do
      translated_text = ElpaisRss.Translate.translate(article_text)
      %{title: title, text: compose_article_text(article_text, translated_text)}
    end
  end

  defp full_article(%{id: id} = entry, feed_body) do
    with %{title: title, article_text: text} <- summarize(id),
         :ok <- validate(title, text) do
      {:ok, title, text}
    else
      error -> feed_article(entry, feed_body, error)
    end
  end

  defp summarize(id) do
    Readability.summarize(id)
  rescue
    error in HTTPoison.Error -> {:error, error}
  end

  defp feed_article(%{title: title, id: id}, feed_body, page_error) do
    case excerpt(feed_body) do
      "" -> {:error, {:no_article_or_excerpt, page_error}}
      text -> {:ok, title, text <> "\n\nArtículo completo: #{id}"}
    end
  end

  @doc "Plain text of the first item's content:encoded, which FeederEx does not expose"
  def excerpt(feed_body) do
    {doc, _} = feed_body |> :binary.bin_to_list() |> :xmerl_scan.string(quiet: true)

    case :xmerl_xpath.string(~c"//item", doc) do
      [item | _] ->
        {:xmlObj, :string, html} = :xmerl_xpath.string(~c"string(content:encoded)", item)
        html |> List.to_string() |> paragraphs()

      [] ->
        ""
    end
  end

  defp paragraphs(html) do
    html
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("p")
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
    |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "Seguir leyendo")))
    |> Enum.join("\n\n")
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
