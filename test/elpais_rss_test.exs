defmodule ElpaisRssTest do
  use ExUnit.Case

  import Plug.Conn

  @spanish String.duplicate("El niño lee el artículo. ", 10) |> String.trim()
  @english String.duplicate("The boy reads the article. ", 10) |> String.trim()

  setup do
    previous = Application.get_all_env(:elpais_rss)
    on_exit(fn -> Application.put_all_env(elpais_rss: previous) end)

    Application.put_all_env(
      elpais_rss: [
        aws_access_key: "key",
        aws_secret_key: "secret",
        el_pais_rss_url: "https://feeds.elpais.com/feed",
        google_gemini_api_key: "key",
        mailchimp_api_key: "key",
        mailchimp_unsubscribe_endpoint: "https://us13.api.mailchimp.com/members"
      ]
    )
  end

  test "emails the translated article to every subscriber" do
    stub_services()

    ElpaisRss.run()

    assert_received {:members_query, %{"status" => "subscribed", "count" => "1000"}}
    assert_received {:sent, %{"Destination.ToAddresses.member.1" => "a@example.com"} = email}
    assert_received {:sent, %{"Destination.ToAddresses.member.1" => "b@example.com"}}
    refute_received {:sent, _}

    assert email["Source"] == "hello@spanish.iacut.one"
    assert email["Message.Subject.Data"] == "Noticia de prueba"
    assert email["Message.Body.Text.Data"] =~ @spanish <> "\n\n" <> @english
    assert email["Message.Body.Text.Data"] =~ "Artículo completo: https://elpais.com/1"
    assert email["Message.Body.Text.Data"] =~ "Unsubscribe: "
  end

  test "skips stories without enough text" do
    stub_services(feed: {200, feed([{"Vacía", ""}, {"Breve", "<p>Corto.</p>"}, {"Completa", "<p>#{@spanish}</p>"}])})

    ElpaisRss.run()

    assert_received {:sent, %{"Message.Subject.Data" => "Completa", "Message.Body.Text.Data" => text}}
    assert text =~ "https://elpais.com/3"
  end

  test "sends nothing when no story has text" do
    stub_services(feed: {200, feed([{"Vacía", ""}])})

    assert_raise RuntimeError, ~r/no_story_with_text/, fn -> ElpaisRss.run() end
    refute_received {:sent, _}
  end

  test "sends nothing when the feed is blocked" do
    stub_services(feed: {403, "<p>Please enable JS</p>"})

    assert_raise RuntimeError, ~r/feed_status, 403/, fn -> ElpaisRss.run() end
    refute_received {:sent, _}
  end

  test "sends nothing when Gemini returns an error" do
    stub_services(gemini: {400, %{error: %{message: "API key not valid"}}})

    assert_raise RuntimeError, ~r/HTTP 400.*API key not valid/, fn -> ElpaisRss.run() end
    refute_received {:sent, _}
  end

  test "sends nothing when the answer has no English" do
    stub_services(gemini: {200, gemini(@spanish)})

    assert_raise RuntimeError, ~r/too short/, fn -> ElpaisRss.run() end
    refute_received {:sent, _}
  end

  test "sends nothing when MailChimp returns an error" do
    stub_services(mailchimp: {401, %{status: 401}})

    assert_raise RuntimeError, ~r/MailChimp/, fn -> ElpaisRss.run() end
    refute_received {:sent, _}
  end

  test "keeps the subscriber's address out of SES errors" do
    stub_services(
      mailchimp: {200, members(["a@example.com"])},
      ses: {400, "<Code>MessageRejected</Code><Message>a@example.com</Message>"}
    )

    error = assert_raise RuntimeError, ~r/failed to send 1 of 1/, fn -> ElpaisRss.run() end
    assert error.message =~ "[recipient]"
    refute error.message =~ "a@example.com"
  end

  # Each service replies with {status, body}; pass one to override its default
  defp stub_services(overrides \\ []) do
    replies =
      Map.merge(
        %{
          feed: {200, feed([{"Noticia de prueba", "<p>#{@spanish}</p><p><a href=\"x\">Seguir leyendo</a></p>"}])},
          gemini: {200, gemini(@spanish <> "\n\n" <> @english)},
          mailchimp: {200, members(["a@example.com", "b@example.com"])},
          ses: {200, "<SendEmailResponse/>"}
        },
        Map.new(overrides)
      )

    Req.Test.stub(ElpaisRss, fn conn ->
      case conn.host do
        "feeds.elpais.com" ->
          reply_xml(conn, replies.feed)

        "generativelanguage.googleapis.com" ->
          reply_json(conn, replies.gemini)

        "us13.api.mailchimp.com" ->
          send(self(), {:members_query, URI.decode_query(conn.query_string)})
          reply_json(conn, replies.mailchimp)

        "email.us-east-1.amazonaws.com" ->
          {:ok, body, conn} = read_body(conn)
          send(self(), {:sent, URI.decode_query(body)})
          reply_xml(conn, replies.ses)
      end
    end)
  end

  defp reply_json(conn, {status, body}), do: conn |> put_status(status) |> Req.Test.json(body)

  # El País compresses its feed when asked to, which once broke parsing
  defp reply_xml(conn, {status, body}) do
    conn = put_resp_content_type(conn, "text/xml")

    if conn |> get_req_header("accept-encoding") |> Enum.join() =~ "gzip" do
      conn |> put_resp_header("content-encoding", "gzip") |> send_resp(status, :zlib.gzip(body))
    else
      send_resp(conn, status, body)
    end
  end

  defp gemini(text), do: %{candidates: [%{content: %{parts: [%{text: text}]}}]}

  defp members(emails), do: %{members: Enum.map(emails, &%{email_address: &1})}

  defp feed(stories) do
    items =
      for {{title, html}, i} <- Enum.with_index(stories, 1) do
        "<item><title>#{title}</title><link>https://elpais.com/#{i}</link>" <>
          "<content:encoded><![CDATA[#{html}]]></content:encoded></item>"
      end

    """
    <?xml version="1.0" encoding="utf-8"?>
    <rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/"><channel>#{items}</channel></rss>
    """
  end
end
