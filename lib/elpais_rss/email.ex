defmodule ElpaisRss.Email do
  @moduledoc """
  Retrieve emails from provider and email clients
  """

  @from "hello@spanish.iacut.one"

  @doc "Fetch subscriber emails from MailChimp"
  def fetch do
    url = Application.fetch_env!(:elpais_rss, :mailchimp_unsubscribe_endpoint)
    # MailChimp returns only 10 members by default; 1000 is the maximum per request
    params = [status: "subscribed", count: 1000]

    with {:ok, %{body: body}} <- HTTPoison.get(url, headers(), params: params),
         {:ok, %{"members" => members}} <- Jason.decode(body) do
      Enum.map(members, & &1["email_address"])
    end
  end

  @doc "Send emails with AWS SES. Attempts every recipient, then raises if any send failed."
  def send(article, emails) do
    %{title: title, text: text} = article

    failures =
      Enum.flat_map(emails, fn email ->
        case send_one(email, title, text) do
          {:ok, _} -> []
          # Actions logs are public, so keep subscriber addresses out of them
          {:error, reason} -> [String.replace(inspect(reason), email, "[recipient]")]
        end
      end)

    if failures != [] do
      raise "SES failed to send #{length(failures)} of #{length(emails)} emails: " <>
              Enum.join(Enum.uniq(failures), "; ")
    end

    :ok
  end

  defp send_one(email, title, text) do
    ExAws.SES.send_email(
      %{to: [email], bcc: [], cc: []},
      %{
        body: %{text: %{data: text, charset: "UTF-8"}},
        subject: %{data: title, charset: "UTF-8"}
      },
      @from
    )
    |> ExAws.request(
      access_key_id: Application.fetch_env!(:elpais_rss, :aws_access_key),
      secret_access_key: Application.fetch_env!(:elpais_rss, :aws_secret_key)
    )
  end

  defp headers do
    credentials_encoded = Base.encode64("anystring:#{auth()}")

    [{"Authorization", "Basic #{credentials_encoded}"}]
  end

  defp auth do
    Application.fetch_env!(:elpais_rss, :mailchimp_api_key)
  end
end
