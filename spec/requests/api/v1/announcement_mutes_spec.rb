# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'API V1 announcement mutes' do
  include_context 'with API authentication', oauth_scopes: 'read'

  # Independent of the replacement read/write API: assert committed rows.
  def mute_rows
    ActiveRecord::Base.connection.select_all(
      'SELECT account_id, announcement_id, created_at, updated_at FROM announcement_mutes ORDER BY id'
    ).to_a
  end

  # The retired AnnouncementReaction class was deleted; count its table instead.
  def reaction_row_count(reaction)
    ActiveRecord::Base.connection.select_value(
      ActiveRecord::Base.sanitize_sql_array(
        ['SELECT COUNT(*) FROM announcement_reactions WHERE account_id = ? AND announcement_id = ? AND name = ?',
         reaction.account_id, reaction.announcement_id, reaction.name]
      )
    )
  end

  describe 'POST /api/v1/announcements/:id/dismiss' do
    let!(:announcement) { Fabricate(:announcement) }

    context 'with a write:accounts token' do
      let(:scopes) { 'write:accounts' }

      it 'creates exactly one mute row and renders an empty body', :aggregate_failures do
        post "/api/v1/announcements/#{announcement.id}/dismiss", headers: headers

        expect(response).to have_http_status(200)
        expect(response.body).to eq('{}')
        expect(mute_rows.size).to eq(1)
        expect(mute_rows.first).to include('account_id' => user.account_id, 'announcement_id' => announcement.id)
        expect(mute_rows.first['created_at']).to be_present
        expect(mute_rows.first['updated_at']).to be_present
      end

      it 'is idempotent and leaves the existing row untouched', :aggregate_failures do
        post "/api/v1/announcements/#{announcement.id}/dismiss", headers: headers
        first = mute_rows

        travel 1.hour do
          post "/api/v1/announcements/#{announcement.id}/dismiss", headers: headers
        end

        expect(response).to have_http_status(200)
        expect(mute_rows).to eq(first)
      end

      it 'keeps rows scoped to the dismissing account', :aggregate_failures do
        other = Fabricate(:account)
        Fabricate(:announcement_mute, account: other, announcement: announcement)

        post "/api/v1/announcements/#{announcement.id}/dismiss", headers: headers

        expect(response).to have_http_status(200)
        expect(mute_rows.pluck('account_id')).to contain_exactly(other.id, user.account_id)
      end

      it 'returns 404 for an unknown announcement and writes nothing', :aggregate_failures do
        post '/api/v1/announcements/0/dismiss', headers: headers

        expect(response).to have_http_status(404)
        expect(response.parsed_body).to eq({ 'error' => 'Record not found' })
        expect(mute_rows).to be_empty
      end

      it 'returns 404 for an unpublished announcement and writes nothing', :aggregate_failures do
        unpublished = Fabricate(:announcement, published: false, scheduled_at: 1.day.from_now)

        post "/api/v1/announcements/#{unpublished.id}/dismiss", headers: headers

        expect(response).to have_http_status(404)
        expect(mute_rows).to be_empty
      end
    end

    context 'without a token' do
      it 'returns 401 and writes nothing', :aggregate_failures do
        post "/api/v1/announcements/#{announcement.id}/dismiss"

        expect(response).to have_http_status(401)
        expect(mute_rows).to be_empty
      end
    end

    context 'with a read-only token' do
      it 'returns 403 and writes nothing', :aggregate_failures do
        post "/api/v1/announcements/#{announcement.id}/dismiss", headers: headers

        expect(response).to have_http_status(403)
        expect(mute_rows).to be_empty
      end
    end
  end

  describe 'GET /api/v1/announcements' do
    let!(:muted) { Fabricate(:announcement) }
    let!(:unmuted) { Fabricate(:announcement) }
    let!(:other_muted) { Fabricate(:announcement) }

    before do
      Fabricate(:announcement_mute, account: user.account, announcement: muted)
      Fabricate(:announcement_mute, account: Fabricate(:account), announcement: other_muted)
    end

    it 'reports read only for the current account muted announcements', :aggregate_failures do
      get '/api/v1/announcements', headers: headers

      expect(response).to have_http_status(200)
      flags = response.parsed_body.to_h { |item| [item['id'], item['read']] }
      expect(flags).to eq(
        muted.id.to_s => true,
        unmuted.id.to_s => false,
        other_muted.id.to_s => false
      )
    end
  end

  describe 'teardown' do
    let!(:announcement) { Fabricate(:announcement) }

    before do
      Fabricate(:announcement_mute, account: user.account, announcement: announcement)
    end

    it 'removes the mute rows with the account', :aggregate_failures do
      account = Fabricate(:account)
      Fabricate(:announcement_mute, account: account, announcement: announcement)

      account.destroy!

      expect(mute_rows.pluck('account_id')).to eq([user.account_id])
    end

    it 'keeps the mute rows when the account destroy rolls back', :aggregate_failures do
      account = Fabricate(:account)
      Fabricate(:announcement_mute, account: account, announcement: announcement)

      ActiveRecord::Base.transaction do
        account.destroy!
        raise ActiveRecord::Rollback
      end

      expect(mute_rows.pluck('account_id')).to contain_exactly(user.account_id, account.id)
    end

    it 'removes the mute rows with the announcement', :aggregate_failures do
      reaction = Fabricate(:announcement_reaction, account: user.account, announcement: announcement)

      announcement.destroy!

      expect(mute_rows).to be_empty
      expect(reaction_row_count(reaction)).to eq(0)
    end

    it 'keeps the mute rows when the announcement destroy rolls back', :aggregate_failures do
      ActiveRecord::Base.transaction do
        announcement.destroy!
        raise ActiveRecord::Rollback
      end

      expect(mute_rows.pluck('account_id')).to eq([user.account_id])
    end
  end
end
