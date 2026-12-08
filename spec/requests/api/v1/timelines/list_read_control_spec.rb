# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'List timeline read control' do
  include_context 'with API authentication', oauth_scopes: 'read:lists'

  it 'uses the existing native timeline on a populated feed without dispatching a Lists metadata reader' do
    list = Fabricate(:list, account: user.account)
    author = Fabricate(:account)
    user.account.follow!(author)
    list.accounts << author
    statuses = Fabricate.times(2, :status, account: author)
    redis.zadd(FeedManager.instance.key(:list, list.id), statuses.map { |status| [status.id, status.id] })
    path = "/api/v1/timelines/list/#{list.id}?limit=1"
    events = []
    observer = ->(*args) { events << args.last.slice(:endpoint, :path) }
    result = -> { [response.status, response.body, response.headers.values_at('Link', 'Content-Type', 'ETag', 'Cache-Control')] }

    get path, headers: headers
    expect(response).to have_http_status(200)
    expect(response.headers['Link']).to include('rel="next"', 'rel="prev"')
    expect(response.parsed_body.pluck('id')).to eq([statuses.last.id.to_s])
    stock = result.call

    ActiveSupport::Notifications.subscribed(observer, /\Anative\.(?:status_read|web_client_read)\z/) do
      get path, headers: headers.merge('X-Qsql-Native' => '1')
    end
    expect(result.call).to eq(stock)
    expect(events).to eq([{ endpoint: :list, path: :native }])
  end
end
