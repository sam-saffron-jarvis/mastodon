# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Severed Relationships' do
  let(:account_rs_event) { Fabricate(:account_relationship_severance_event) }
  let(:user) { account_rs_event.account.user }

  before { sign_in user }

  describe 'GET /severed_relationships/:id/following' do
    it 'returns a CSV file with correct data' do
      get following_severed_relationship_path(account_rs_event, format: :csv)

      expect(response)
        .to have_http_status(200)
      expect(response.content_type)
        .to start_with('text/csv')
      expect(response)
        .to have_attachment("following-example.com-#{Date.current}.csv")
      expect(response.body)
        .to include('Account address')
    end

    context 'when the user is not the subject of the event' do
      let(:user) { Fabricate(:user) }

      it 'returns a 404' do
        get following_severed_relationship_path(account_rs_event, format: :csv)

        expect(response)
          .to have_http_status(404)
      end
    end
  end

  describe 'GET /severed_relationships/:id/followers' do
    it 'returns a CSV file with correct data' do
      get followers_severed_relationship_path(account_rs_event, format: :csv)

      expect(response)
        .to have_http_status(200)
      expect(response.content_type)
        .to start_with('text/csv')
      expect(response)
        .to have_attachment("followers-example.com-#{Date.current}.csv")
      expect(response.body)
        .to include('Account address')
    end

    context 'when the user is not the subject of the event' do
      let(:user) { Fabricate(:user) }

      it 'returns a 404' do
        get followers_severed_relationship_path(account_rs_event, format: :csv)

        expect(response)
          .to have_http_status(404)
      end
    end
  end

  describe 'CSV export for a shared severance event' do
    it 'exports only lost following for the requesting account, newest first, with original preferences' do
      event = account_rs_event.relationship_severance_event
      account = account_rs_event.account
      first = Fabricate(:account, username: 'earlier', domain: 'example.com')
      last = Fabricate(:account, username: 'later', domain: 'example.com')
      Fabricate(:severed_relationship, relationship_severance_event: event, local_account: account, remote_account: first, direction: :active, show_reblogs: false, notify: true, languages: %w(en fr))
      Fabricate(:severed_relationship, relationship_severance_event: event, local_account: account, remote_account: last, direction: :active, show_reblogs: true, notify: false)
      Fabricate(:severed_relationship, relationship_severance_event: event, local_account: account, remote_account: last, direction: :passive)
      Fabricate(:severed_relationship, relationship_severance_event: event, direction: :active)
      Fabricate(:severed_relationship, local_account: account, direction: :active)

      get following_severed_relationship_path(account_rs_event, format: :csv)

      expect(response).to have_http_status(:ok)
      expect(CSV.parse(response.body, headers: true).map(&:fields)).to eq([
        ['later@example.com', 'true', 'false', nil],
        ['earlier@example.com', 'false', 'true', 'en, fr'],
      ])
    end
  end
end
