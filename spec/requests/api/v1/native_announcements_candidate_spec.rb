# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Announcement read behavior', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read'

  let(:path) { '/api/v1/announcements' }

  it 'batches viewer data once while retaining status visibility, linkification, and chronology', :aggregate_failures do
    public_status = Fabricate(:status)
    private_status = Fabricate(:status, visibility: :private)
    earlier = Fabricate(:announcement, text: 'Cat news #Caturday', starts_at: 3.days.ago, ends_at: 2.days.ago, status_ids: [public_status.id, private_status.id])
    later = Fabricate(:announcement, text: 'Dog news & https://example.org/dogs')
    Fabricate(:announcement, published: false, scheduled_at: 1.day.from_now)
    Fabricate(:announcement_mute, announcement: earlier, account: user.account)
    emoji = Fabricate(:custom_emoji)
    Fabricate(:announcement_reaction, announcement: earlier, account: user.account, name: emoji.shortcode, created_at: 1.hour.ago)
    Fabricate(:announcement_reaction, announcement: earlier, account: Fabricate(:account), name: '👍')

    queries = capture_notifications('sql.qsql') { read_announcements }
    labels = queries.filter_map { |event| event.payload[:label] }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to match([
      a_hash_including(id: earlier.id.to_s, read: true, statuses: [include(id: public_status.id.to_s)], tags: [include(name: 'caturday')],
                       reactions: [include(name: emoji.shortcode, me: true, url: a_kind_of(String)), include(name: '👍', me: false)]),
      a_hash_including(id: later.id.to_s, read: false, content: a_string_including('href="https://example.org/dogs"'), reactions: []),
    ])
    expect(labels.grep(/Announcements::Queries::(?:Published|MutedIds|PageReactions)/)).to eq(%w(
      Announcements::Queries::Published Announcements::Queries::MutedIds Announcements::Queries::PageReactions
    ))
  end

  it 'does not read reactions when disabled', :aggregate_failures do
    allow(Rails.configuration.x.mastodon).to receive(:disable_announcement_reactions).and_return(true)
    Fabricate(:announcement)

    queries = capture_notifications('sql.qsql') { read_announcements }

    expect(response.parsed_body.sole).to include(reactions_allowed: false, reactions: [])
    expect(queries.filter_map { |event| event.payload[:label] }).not_to include('Announcements::Queries::PageReactions')
  end

  it 'denies unknown and ownerless tokens before reading any announcements', :aggregate_failures do
    ownerless = Fabricate(:accessible_access_token, resource_owner_id: nil, scopes: 'read')
    ['unknown-announcement-credential', ownerless.token].each do |credential|
      { nil => 422, 'true' => 401 }.each do |restriction, status|
        ClimateControl.modify DISALLOW_UNAUTHENTICATED_API_ACCESS: restriction do
          reads = capture_notifications('sql.qsql') { read_announcements(credential:) }
          expect(response).to have_http_status(status)
          expect(reads.filter_map { |event| event.payload[:label] }).not_to include('Announcements::Queries::Published')
        end
      end
    end
  end

  it 'preserves the stock index exception for scope, expiry and revocation', :aggregate_failures do
    announcement = Fabricate(:announcement)
    token.update_columns(scopes: 'write:statuses', created_at: 1.day.ago, expires_in: 60, revoked_at: 1.hour.ago)

    read_announcements

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id)).to eq([announcement.id.to_s])
  end

  it 'tracks an overdue owned token before rendering, even if revoked', :aggregate_failures do
    announcement = Fabricate(:announcement)
    token.update_columns(last_used_at: 25.hours.ago, last_used_ip: '192.0.2.10', revoked_at: 2.days.ago)
    allow(redis).to receive(:publish).and_call_original

    freeze_time do
      read_announcements(request_headers: { 'REMOTE_ADDR' => '2001:db8::21' })
      expect(token.reload).to have_attributes(last_used_at: Time.current.floor(6), last_used_ip: IPAddr.new('2001:db8::21'))
    end

    expect(response.parsed_body.sole).to include(id: announcement.id.to_s)
    expect(redis).to have_received(:publish).with("timeline:access_token:#{token.id}", { event: :kill }.to_json).once
  end

  it 'tracks an overdue ownerless token before denying the index', :aggregate_failures do
    ownerless = Fabricate(:accessible_access_token, resource_owner_id: nil, scopes: 'read', last_used_at: 25.hours.ago, last_used_ip: '192.0.2.10')

    ClimateControl.modify DISALLOW_UNAUTHENTICATED_API_ACCESS: nil do
      freeze_time do
        read_announcements(credential: ownerless.token, request_headers: { 'REMOTE_ADDR' => '192.0.2.11' })
        expect(ownerless.reload).to have_attributes(last_used_at: Time.current.floor(6), last_used_ip: IPAddr.new('192.0.2.11'))
      end
    end
    expect(response).to have_http_status(:unprocessable_content)
  end

  it 'uses the latest token owner when an independent write completes before controller authentication', :aggregate_failures do
    announcement = Fabricate(:announcement)
    replacement = Fabricate(:user)
    Fabricate(:announcement_mute, announcement:, account: replacement.account)
    owner_id = replacement.id
    record = token
    after_throttle do
      on_separate_database_connection(ApplicationRecord) { record.update_column(:resource_owner_id, owner_id) }
      1
    end

    read_announcements
    expect(@interposed).to be(true)
    expect(response.parsed_body.sole).to include(id: announcement.id.to_s, read: true)
    read_announcements
    expect(response.parsed_body.sole).to include(id: announcement.id.to_s, read: true)
  end

  it 'uses the new token owner after a same-request write', :aggregate_failures do
    announcement = Fabricate(:announcement)
    replacement = Fabricate(:user)
    Fabricate(:announcement_mute, announcement:, account: replacement.account)
    target = Doorkeeper::AccessToken.find(token.id)
    after_throttle { target.update_column(:resource_owner_id, replacement.id) ? 1 : 0 }

    read_announcements

    expect(@interposed).to be(true)
    expect(response.parsed_body.sole).to include(id: announcement.id.to_s, read: true)
  end

  it 'sees an owner suspended on another connection after throttle classification', :aggregate_failures do
    account = user.account
    after_throttle do
      on_separate_database_connection(ApplicationRecord) { account.update_column(:suspended_at, Time.current) }
      1
    end

    read_announcements

    expect(@interposed).to be(true)
    expect(response).to have_http_status(:forbidden)
  end

  it 'uses the surrounding transaction to read a newly published announcement' do
    auth_headers = headers
    ApplicationRecord.transaction do
      announcement = Fabricate(:announcement)
      get path, headers: auth_headers
      expect(response.parsed_body.pluck(:id)).to eq([announcement.id.to_s])
      raise ActiveRecord::Rollback
    end
    expect(Announcement.published).to be_empty
  end

  private

  def read_announcements(credential: token.token, request_headers: {})
    get path, headers: { 'Accept' => 'application/json', 'Authorization' => "Bearer #{credential}" }.merge(request_headers)
  end

  def after_throttle
    @interposed = false
    bucket = "throttle_per_token_api:#{token.id}"
    allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, key, period|
      count.call(key, period).tap do
        next if key != bucket || @interposed

        @interposed = yield == 1
      end
    end
  end
end
