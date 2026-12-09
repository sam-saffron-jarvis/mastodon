# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native announcements' do
  include_context 'with API authentication', oauth_scopes: 'read'

  def read_announcements(path, request_headers)
    events = []
    observer = ->(*args) { events << args.last.slice(:endpoint, :path, :reason) }
    ActiveSupport::Notifications.subscribed(observer, 'native.web_client_read') { get path, headers: request_headers }

    [[response.status, response.body, response.headers.values_at('Link', 'ETag', 'Cache-Control', 'Vary')], events]
  end

  def expect_parity(path: '/api/v1/announcements', request_headers: headers, status: 200, route: :native, reason: :supported)
    stock, stock_events = read_announcements(path, request_headers)
    candidate, candidate_events = read_announcements(path, request_headers.merge('X-Qsql-Native' => '1'))

    expect(stock.first).to eq(status)
    expect(stock_events).to be_empty
    expect(candidate).to eq(stock)
    expect(candidate_events).to eq(route ? [{ endpoint: :announcements, path: route, reason: }] : [])
    JSON.parse(stock[1])
  end

  it 'returns published announcements in chronological order with viewer-specific read and grouped reactions' do
    later = Fabricate(:announcement, text: 'Cat news & https://example.com/cats')
    earlier = Fabricate(:announcement, all_day: true, starts_at: 3.days.ago, ends_at: 2.days.ago, status_ids: [])
    unpublished = Fabricate(:announcement, published: false, scheduled_at: 1.day.from_now)
    other = Fabricate(:account)
    Fabricate(:announcement_mute, account: user.account, announcement: earlier)
    Fabricate(:announcement_mute, account: other, announcement: later)
    Fabricate(:announcement_reaction, account: other, announcement: earlier, name: '👍', created_at: 1.hour.ago)
    Fabricate(:announcement_reaction, account: user.account, announcement: earlier, name: '👍', created_at: 30.minutes.ago)
    Fabricate(:announcement_reaction, account: other, announcement: earlier, name: '❤️', created_at: 10.minutes.ago)
    Fabricate(:announcement_reaction, account: user.account, announcement: unpublished, name: '❤️')

    expect(expect_parity).to match([
      a_hash_including('id' => earlier.id.to_s, 'all_day' => true, 'read' => true,
                       'reactions' => [{ 'name' => '👍', 'count' => 2, 'me' => true }, { 'name' => '❤️', 'count' => 1, 'me' => false }]),
      a_hash_including('id' => later.id.to_s, 'read' => false, 'content' => a_string_including('href="https://example.com/cats"'), 'reactions' => []),
    ])
  end

  it 'keeps anonymous and suspended viewers behind stock authorization' do
    Fabricate(:announcement)

    expect_parity(request_headers: {}, status: 422, route: nil)

    user.account.update!(suspended_at: Time.current)
    expect_parity(status: 403, route: nil)
  end

  it 'keeps status references on stock, including their visibility filtering' do
    public_status = Fabricate(:status)
    private_status = Fabricate(:status, visibility: :private)
    Fabricate(:announcement, status_ids: [public_status.id, private_status.id])

    expect(expect_parity(route: :fallback, reason: :status_references).sole.fetch('statuses').pluck('id')).to eq([public_status.id.to_s])
  end

  it 'keeps rich text and custom reactions on stock' do
    emoji = Fabricate(:custom_emoji)
    announcement = Fabricate(:announcement, text: 'Cat news')
    reaction = Fabricate(:announcement_reaction, account: user.account, announcement:, name: emoji.shortcode)

    expect(expect_parity(route: :fallback, reason: :custom_reactions).sole.fetch('reactions').sole).to include('name' => emoji.shortcode, 'url' => a_kind_of(String))

    reaction.destroy!
    announcement.update!(text: 'Cat news #Caturday')
    expect(expect_parity(route: :fallback, reason: :rich_text).sole.fetch('tags').sole).to include('name' => 'caturday')
  end

  it 'keeps unsupported request parameters on stock' do
    Fabricate(:announcement)

    expect_parity(path: '/api/v1/announcements?offset=1', route: :fallback, reason: :unsupported_params)
  end
end
