# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Published announcements' do
  include_context 'with API authentication', oauth_scopes: 'read'

  def read_announcements(path: '/api/v1/announcements', request_headers: headers, status: 200)
    get path, headers: request_headers
    expect(response).to have_http_status(status)
    JSON.parse(response.body)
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

    expect(read_announcements).to match([
      a_hash_including('id' => earlier.id.to_s, 'all_day' => true, 'read' => true,
                       'reactions' => [{ 'name' => '👍', 'count' => 2, 'me' => true }, { 'name' => '❤️', 'count' => 1, 'me' => false }]),
      a_hash_including('id' => later.id.to_s, 'read' => false, 'content' => a_string_including('href="https://example.com/cats"'), 'reactions' => []),
    ])
  end

  it 'keeps anonymous and suspended viewers behind stock authorization' do
    Fabricate(:announcement)

    read_announcements(request_headers: {}, status: 422)

    user.account.update!(suspended_at: Time.current)
    read_announcements(status: 403)
  end

  it 'includes only distributable status references' do
    public_status = Fabricate(:status)
    private_status = Fabricate(:status, visibility: :private)
    Fabricate(:announcement, status_ids: [public_status.id, private_status.id])

    expect(read_announcements().sole.fetch('statuses').pluck('id')).to eq([public_status.id.to_s])
  end

  it 'retains rich text and custom reactions' do
    emoji = Fabricate(:custom_emoji)
    announcement = Fabricate(:announcement, text: 'Cat news')
    reaction = Fabricate(:announcement_reaction, account: user.account, announcement:, name: emoji.shortcode)

    expect(read_announcements().sole.fetch('reactions').sole).to include('name' => emoji.shortcode, 'url' => a_kind_of(String))

    reaction.destroy!
    announcement.update!(text: 'Cat news #Caturday')
    expect(read_announcements().sole.fetch('tags').sole).to include('name' => 'caturday')
  end

  it 'keeps unsupported request parameters on stock' do
    Fabricate(:announcement)

    expected = read_announcements
    expect(read_announcements(path: '/api/v1/announcements?offset=1', request_headers: headers.merge('X-Qsql-Native' => '1'))).to eq(expected)
  end
end
