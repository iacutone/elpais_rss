defmodule ElpaisRss.Translate do
  @moduledoc """
  Translate Spanish text into English
  """

  @model_url "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent"

  @prompt """
  The user message is a news article in Spanish. Reply with the whole article, paragraph by \
  paragraph: first the original Spanish paragraph, unchanged, then its English translation as a \
  separate paragraph. Leave a blank line between paragraphs. Do not add labels, comments or formatting.
  """

  # Spanish plus English comes to about twice the original length
  @min_length_ratio 1.5

  @doc "Return the text with an English translation after each paragraph, or raise"
  def translate(text) do
    response =
      Req.post!(Application.get_env(:elpais_rss, :gemini_url, @model_url),
        headers: [{"x-goog-api-key", Application.fetch_env!(:elpais_rss, :google_gemini_api_key)}],
        json: %{
          system_instruction: %{parts: [%{text: @prompt}]},
          contents: [%{parts: [%{text: text}]}]
        },
        receive_timeout: :timer.seconds(60),
        retry: :transient
      )

    case response do
      %{status: 200, body: %{"candidates" => [%{"content" => %{"parts" => parts}} | _]}} ->
        parts |> Enum.map_join(&Map.get(&1, "text", "")) |> check_length!(text)

      %{status: status, body: body} ->
        raise "Gemini returned no translation (HTTP #{status}): #{inspect(body, printable_limit: 500)}"
    end
  end

  defp check_length!(translated, original) do
    if String.length(translated) < @min_length_ratio * String.length(original) do
      raise "Gemini's answer is too short to include both Spanish and English"
    end

    translated
  end
end
