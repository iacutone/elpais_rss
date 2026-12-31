defmodule ElpaisRss.Article do
  @moduledoc """
  Retrieve the latest article
  """

  # Some stories in the feed have little or no text, so skip those
  @min_length 200

  @doc """
  Translate the first feed story that has enough text.

  Uses the text in the feed because El País blocks requests for the article pages.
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

    with {:ok, %{status: 200, body: body}} <- Req.get(url(), headers: headers),
         %{title: title, link: link, text: text} <- first_story(body) do
      %{title: title, text: compose(ElpaisRss.Translate.translate(text), link)}
    else
      {:ok, %{status: status}} -> {:error, {:feed_status, status}}
      nil -> {:error, :no_story_with_text}
      error -> error
    end
  end

  defp first_story(body) do
    {feed, _} = body |> :binary.bin_to_list() |> :xmerl_scan.string(quiet: true)

    ~c"//item"
    |> :xmerl_xpath.string(feed)
    |> Stream.map(fn item ->
      %{
        title: value(item, ~c"string(title)"),
        link: value(item, ~c"string(link)"),
        text: item |> value(~c"string(content:encoded)") |> paragraphs()
      }
    end)
    |> Enum.find(&(String.length(&1.text) >= @min_length))
  end

  defp value(item, xpath) do
    {:xmlObj, :string, value} = :xmerl_xpath.string(xpath, item)
    List.to_string(value)
  end

  defp paragraphs(html) do
    html
    |> Floki.parse_fragment!()
    |> Floki.find("p")
    |> Enum.map(&(&1 |> Floki.text() |> String.trim()))
    |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "Seguir leyendo")))
    |> Enum.join("\n\n")
  end

  defp compose(text, link) do
    """
    #{text}

    Artículo completo: #{link}

    Unsubscribe: https://amazonaws.us13.list-manage.com/unsubscribe?u=93b41a1871734324d088abc68&id=208637560c
    """
  end

  defp url do
    Application.fetch_env!(:elpais_rss, :el_pais_rss_url)
  end
end
