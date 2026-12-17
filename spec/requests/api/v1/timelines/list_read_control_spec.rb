# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'List timeline read control' do
  include_context 'with API authentication', oauth_scopes: 'read:lists'

  it 'keeps pagination and the same serialized feed regardless of the retired experiment header' do
    list = Fabricate(:list, account: user.account)
    author = Fabricate(:account)
    user.account.follow!(author)
    list.add_members!(author)
    statuses = [Fabricate(:status, account: author, created_at: 2.minutes.ago), Fabricate(:status, account: author, created_at: 1.minute.ago)]
    redis.zadd(FeedManager.instance.key(:list, list.id), statuses.map { |status| [status.id, status.id] })
    path = "/api/v1/timelines/list/#{list.id}?limit=1"
    result = -> { [response.status, response.body, response.headers.values_at('Link', 'Content-Type', 'ETag', 'Cache-Control')] }

    get path, headers: headers
    expect(response).to have_http_status(200)
    expect(response.headers['Link']).to include('rel="next"', 'rel="prev"')
    expect(response.parsed_body.pluck('id')).to eq([statuses.last.id.to_s])
    stock = result.call

    get path, headers: headers.merge('X-Qsql-Native' => '1')
    expect(result.call).to eq(stock)

    get "/api/v1/timelines/list/#{list.id}?min_id=#{statuses.first.id}&limit=1", headers: headers
    expect(response).to have_http_status(200)
    expect(response.parsed_body.pluck(:id)).to eq([statuses.last.id.to_s])
  end
end
