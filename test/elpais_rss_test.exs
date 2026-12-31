defmodule ElpaisRssTest do
  use ExUnit.Case

  # Stands in for El País, Gemini, MailChimp and SES, and reports each request to the test
  defmodule FakeServer do
    import Plug.Conn

    def init(opts), do: opts

    def call(conn, {test_pid, responses}) do
      {:ok, body, conn} = read_body(conn)
      if conn.request_path == "/", do: send(test_pid, {:sent, URI.decode_query(body)})
      if conn.request_path == "/members", do: send(test_pid, {:members_query, URI.decode_query(conn.query_string)})

      {status, type, body} = Agent.get(responses, & &1[conn.request_path])
      conn |> put_resp_content_type(type) |> compress(status, body) |> send_resp()
    end

    # El País compresses its feed when asked to, which once broke parsing
    defp compress(conn, status, body) do
      if conn |> get_req_header("accept-encoding") |> Enum.join() =~ "gzip" do
        conn |> put_resp_header("content-encoding", "gzip") |> resp(status, :zlib.gzip(body))
      else
        resp(conn, status, body)
      end
    end
  end

  @spanish String.duplicate("El niño lee el artículo. ", 10) |> String.trim()
  @english String.duplicate("The boy reads the article. ", 10) |> String.trim()

  setup do
    responses = start_supervised!({Agent, fn -> %{} end})
    server = start_supervised!({Bandit, plug: {FakeServer, {self(), responses}}, ip: :loopback, port: 0, startup_log: false})
    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    url = "http://localhost:#{port}"

    put_env(:elpais_rss,
      aws_access_key: "key",
      aws_secret_key: "secret",
      el_pais_rss_url: url <> "/feed",
      gemini_url: url <> "/gemini",
      google_gemini_api_key: "key",
      mailchimp_api_key: "key",
      mailchimp_unsubscribe_endpoint: url <> "/members"
    )

    put_env(:ex_aws, ses: [scheme: "http://", host: "localhost", port: port])

    stub_feed(responses, [{"Noticia de prueba", "<p>#{@spanish}</p><p><a href=\"x\">Seguir leyendo</a></p>"}])
    stub_gemini(responses, @spanish <> "\n\n" <> @english)
    stub(responses, "/members", "application/json", ~s({"members":[{"email_address":"a@example.com"},{"email_address":"b@example.com"}]}))
    stub(responses, "/", "text/xml", "<SendEmailResponse/>")

    %{responses: responses}
  end

  test "emails the translated article to every subscriber" do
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

  test "skips stories without enough text", %{responses: responses} do
    stub_feed(responses, [{"Vacía", ""}, {"Breve", "<p>Corto.</p>"}, {"Completa", "<p>#{@spanish}</p>"}])

    ElpaisRss.run()

    assert_received {:sent, %{"Message.Subject.Data" => "Completa", "Message.Body.Text.Data" => text}}
    assert text =~ "https://elpais.com/3"
  end

  test "sends nothing when no story has text", %{responses: responses} do
    stub_feed(responses, [{"Vacía", ""}])

    assert_raise RuntimeError, ~r/no_story_with_text/, fn -> ElpaisRss.run() end
    refute_received {:sent, _}
  end

  test "sends nothing when the feed is blocked", %{responses: responses} do
    stub(responses, "/feed", "text/html", "<p>Please enable JS</p>", 403)

    assert_raise RuntimeError, ~r/feed_status, 403/, fn -> ElpaisRss.run() end
    refute_received {:sent, _}
  end

  test "sends nothing when Gemini returns an error", %{responses: responses} do
    stub(responses, "/gemini", "application/json", ~s({"error":{"message":"API key not valid"}}), 400)

    assert_raise RuntimeError, ~r/HTTP 400.*API key not valid/, fn -> ElpaisRss.run() end
    refute_received {:sent, _}
  end

  test "sends nothing when the answer has no English", %{responses: responses} do
    stub_gemini(responses, @spanish)

    assert_raise RuntimeError, ~r/too short/, fn -> ElpaisRss.run() end
    refute_received {:sent, _}
  end

  test "sends nothing when MailChimp returns an error", %{responses: responses} do
    stub(responses, "/members", "application/json", ~s({"status":401}), 401)

    assert_raise RuntimeError, ~r/MailChimp/, fn -> ElpaisRss.run() end
    refute_received {:sent, _}
  end

  test "keeps the subscriber's address out of SES errors", %{responses: responses} do
    stub(responses, "/", "text/xml", "<Code>MessageRejected</Code><Message>a@example.com</Message>", 400)
    stub(responses, "/members", "application/json", ~s({"members":[{"email_address":"a@example.com"}]}))

    error = assert_raise RuntimeError, ~r/failed to send 1 of 1/, fn -> ElpaisRss.run() end
    assert error.message =~ "[recipient]"
    refute error.message =~ "a@example.com"
  end

  defp stub_feed(responses, stories) do
    items =
      for {{title, html}, i} <- Enum.with_index(stories, 1) do
        "<item><title>#{title}</title><link>https://elpais.com/#{i}</link>" <>
          "<content:encoded><![CDATA[#{html}]]></content:encoded></item>"
      end

    stub(responses, "/feed", "application/xml", """
    <?xml version="1.0" encoding="utf-8"?>
    <rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/"><channel>#{items}</channel></rss>
    """)
  end

  defp stub_gemini(responses, text) do
    body = Jason.encode!(%{candidates: [%{content: %{parts: [%{text: text}]}}]})
    stub(responses, "/gemini", "application/json", body)
  end

  defp stub(responses, path, type, body, status \\ 200) do
    Agent.update(responses, &Map.put(&1, path, {status, type, body}))
  end

  defp put_env(app, values) do
    previous = Application.get_all_env(app)
    on_exit(fn -> Application.put_all_env([{app, previous}]) end)
    Application.put_all_env([{app, values}])
  end
end
