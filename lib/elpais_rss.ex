defmodule ElpaisRss do
  @moduledoc """
  All-encompassing run/0 function for `ElpaisRss`.
  """

  alias ElpaisRss.Article
  alias ElpaisRss.Email

  @doc "Email the first most viewed RSS article entry to MailChimp client list via AWS SES"
  def run do
    article = fetch_article!()
    emails = fetch_emails!()

    :ok = Email.send(article, emails)

    # Not get!/1: a Cronhub outage must not fail the run after emails are sent
    Req.get(Application.fetch_env!(:elpais_rss, :cronhub_url), retry: false)
  end

  defp fetch_article! do
    case Article.fetch() do
      %{title: _, text: _} = article -> article
      error -> raise "Could not fetch article: #{inspect(error, limit: 10, printable_limit: 300)}"
    end
  end

  # Actions logs are public, so don't print the MailChimp response
  defp fetch_emails! do
    case Email.fetch() do
      [_ | _] = emails -> emails
      [] -> raise "MailChimp returned no subscribed emails"
      _ -> raise "Could not fetch subscribers from MailChimp"
    end
  end
end
