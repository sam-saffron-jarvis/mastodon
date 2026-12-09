# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native status reads' do
  let(:viewer) { Fabricate(:user).account }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: viewer.user.id, scopes: 'read:statuses') }

  def read_statuses(path, native: false, params: {})
    headers = { 'Authorization' => "Bearer #{token.token}" }
    headers['X-Qsql-Native'] = '1' if native
    events = []
    observer = ->(*args) { events << args.last.fetch(:path) }
    ActiveSupport::Notifications.subscribed(observer, 'native.status_read') { get path, params:, headers: }
    [response.status, response.body, response.headers['Link'], events]
  end

  def expect_native_parity(path, params: {})
    stock = read_statuses(path, params:)
    native = read_statuses(path, params:, native: true)
    expect(stock.first).to eq(200)
    expect(native).to eq(stock.first(3) + [[:native]])
    JSON.parse(stock[1])
  end

  it 'uses the original status for standalone boost relationship flags' do
    original = Fabricate(:status)
    boost = Fabricate(:status, account: viewer, reblog: original)
    Fabricate(:favourite, account: viewer, status: original)
    Fabricate(:bookmark, account: viewer, status: original)

    body = expect_native_parity("/api/v1/statuses/#{boost.id}")
    expect(body.values_at('favourited', 'reblogged', 'bookmarked')).to eq([true, true, true])
  end

  it 'checks a nested quote author without the timeline presenter’s restricted scope' do
    inner = Fabricate(:status)
    viewer.mute!(inner.account)
    middle = Fabricate(:status)
    Fabricate(:quote, status: middle, quoted_status: inner, state: :accepted)
    top = Fabricate(:status)
    Fabricate(:quote, status: top, quoted_status: middle, state: :accepted)

    body = expect_native_parity("/api/v1/statuses/#{top.id}")
    expect(body.dig('quote', 'quoted_status', 'quote', 'state')).to eq('muted_account')
  end

  it 'applies all required and excluded tags before the limit in both cursor directions' do
    root, alternate, required, second_required, excluded = Fabricate.times(5, :tag)
    first = Fabricate(:status, tags: [alternate, required, second_required])
    Fabricate(:status, tags: [root, required, second_required, excluded])
    Fabricate(:status, tags: [root, required])
    last = Fabricate(:status, tags: [root, alternate, required, second_required])
    cutoff = Fabricate(:status, tags: [root, required, second_required]).id
    path = "/api/v1/timelines/tag/#{root.name}"
    filters = { any: [alternate.name], all: [required.name, second_required.name, required.name.upcase], none: [excluded.name] }

    expect(expect_native_parity(path, params: filters.merge(max_id: cutoff, limit: 2)).pluck('id')).to eq([last.id.to_s, first.id.to_s])
    expect(expect_native_parity(path, params: filters.merge(min_id: first.id, since_id: cutoff, max_id: cutoff, limit: 1)).pluck('id')).to eq([last.id.to_s])
    expect(expect_native_parity(path, params: filters.merge(none: [required.name]))).to be_empty
    expect(expect_native_parity(path, params: filters.merge(none: [second_required.name]))).to be_empty
  end

  it 'deduplicates raw any-tag inputs before applying the stock four-tag cap' do
    root = Fabricate(:tag)
    another = Fabricate(:tag)
    status = Fabricate(:status, tags: [another])
    names = [root.name] * 4 + [another.name]

    body = expect_native_parity("/api/v1/timelines/tag/#{root.name}", params: { any: names })
    expect(body.pluck('id')).to include(status.id.to_s)
  end
end
