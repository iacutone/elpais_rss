defmodule ElpaisRssTest do
  use ExUnit.Case

  import ExUnit.CaptureIO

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

  @article "<p>#{String.duplicate("El niño lee el artículo. ", 30)}</p>"
  @blocked "<p>Please enable JS and disable any ad blocker</p>"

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

    stub(responses, "/feed", "application/xml", """
    <?xml version="1.0" encoding="utf-8"?>
    <rss version="2.0"><channel><title>EL PAÍS</title>
    <item><guid>#{url}/article</guid><title>Noticia</title></item>
    </channel></rss>
    """)

    stub(responses, "/article", "text/html", page(@article))
    stub(responses, "/gemini", "application/json", ~s({"candidates":[{"content":{"parts":[{"text":"Hola / Hello"}]}}]}))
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
    assert email["Message.Body.Text.Data"] =~ "Hola / Hello"
    assert email["Message.Body.Text.Data"] =~ "Unsubscribe: "
  end

  test "sends the Spanish text when translation fails", %{responses: responses} do
    stub(responses, "/gemini", "application/json", ~s({"error":{"code":400}}), 400)

    capture_io(fn -> ElpaisRss.run() end)

    assert_received {:sent, %{"Message.Body.Text.Data" => text}}
    assert text =~ "El niño lee el artículo."
  end

  test "sends nothing when the article page is blocked", %{responses: responses} do
    stub(responses, "/article", "text/html", page(@blocked), 403)

    assert_raise RuntimeError, ~r/article_too_short/, fn -> ElpaisRss.run() end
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

  defp page(body), do: "<html><head><title>Noticia de prueba</title></head><body><article>#{body}</article></body></html>"

  defp stub(responses, path, type, body, status \\ 200) do
    Agent.update(responses, &Map.put(&1, path, {status, type, body}))
  end

  defp put_env(app, values) do
    previous = Application.get_all_env(app)
    on_exit(fn -> Application.put_all_env([{app, previous}]) end)
    Application.put_all_env([{app, values}])
  end
end
