# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native verify credentials' do
  include_context 'with API authentication', user_fabricator: :private_user, oauth_scopes: 'read:accounts'

  let(:account) { user.account }
  let(:native_headers) { headers.merge('X-Qsql-Native' => '1') }

  def read_credentials(request_headers)
    get '/api/v1/accounts/verify_credentials', headers: request_headers
    [response.status, response.media_type, response.body]
  end

  def observe_queries(labels, &block)
    observer = ->(*, payload) { labels << payload[:label] }
    ActiveSupport::Notifications.subscribed(observer, 'sql.qsql', &block)
  end

  def record_pipelines(batches)
    Qsql.with do |db|
      allow(db).to receive(:pipeline).and_wrap_original do |original, &block|
        labels = []
        batches << labels
        observe_queries(labels) { original.call(&block) }
      end
    end
  end

  it 'batches the follow-request count with both profile extras and preserves the stock response bytes' do
    emoji = Fabricate(:custom_emoji)
    requester = Fabricate(:user).account
    account.update!(note: "Hi @#{requester.username} :#{emoji.shortcode}:")
    Fabricate(:follow_request, account: requester, target_account: account)
    Fabricate(:follow_request, account: Fabricate(:account, suspended: true), target_account: account)
    Fabricate(:follow_request, account: Fabricate(:account, requested_deletion: true), target_account: account)
    stock = read_credentials(headers)

    batches = []
    record_pipelines(batches)

    queries = []
    observe_queries(queries) do
      expect(read_credentials(native_headers)).to eq(stock)
    end

    expect(response).to have_http_status(200)
    expect(response.parsed_body.dig(:source, :follow_requests_count)).to eq(1)
    expect(batches).to include(%w(NativeTimelineAccountQueries::Emojis NativeTimelineAccountQueries::ByHandle NativePolledReadQueries::FollowRequests))
    expect(queries.count('NativePolledReadQueries::FollowRequests')).to eq(1)
  end

  it 'does not count follow requests on the native path when the handle requires stock rendering' do
    account.update_column(:username, "! #{account.username}")
    stock = read_credentials(headers)

    queries = []
    observe_queries(queries) do
      expect(read_credentials(native_headers)).to eq(stock)
    end

    expect(response).to have_http_status(200)
    expect(response.parsed_body[:invalid_handle]).to be(true)
    expect(queries).to include('NativeTimelineAccountQueries::ById')
    expect(queries).to_not include('NativePolledReadQueries::FollowRequests')
  end

  it 'only counts follow requests for credentials, including when the profile has no extras' do
    expect(read_credentials(native_headers).first).to eq(200)
    expect(response.parsed_body.dig(:source, :follow_requests_count)).to eq(0)

    queries = []
    observe_queries(queries) do
      get "/api/v1/accounts/#{account.id}", headers: native_headers
    end

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to_not have_key(:source)
    expect(queries).to include('NativeTimelineAccountQueries::ById')
    expect(queries).to_not include('NativePolledReadQueries::FollowRequests')
  end
end
