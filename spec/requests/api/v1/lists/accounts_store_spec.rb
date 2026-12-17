# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Lists native member reads' do
  include_context 'with API authentication', oauth_scopes: 'read:lists'

  let(:list) { Lists::List.create!(user.account, title: 'members') }
  let(:members) { Fabricate.times(3, :account) }

  before do
    members.each do |account|
      user.account.follow!(account)
      list.add_members!(account)
    end
  end

  describe 'GET /api/v1/lists/:id/accounts' do
    it 'returns the visible members in descending id order and pages with max_id', :aggregate_failures do
      get "/api/v1/lists/#{list.id}/accounts", headers: headers, params: { limit: 2 }

      expect(response).to have_http_status(200)
      expect(response.parsed_body.pluck('id')).to eq(members.sort_by(&:id).last(2).reverse.map { |item| item.id.to_s })
      expect(response.headers['Link']).to be_present

      get "/api/v1/lists/#{list.id}/accounts", headers: headers, params: { limit: 2, max_id: members.sort_by(&:id)[1].id }

      expect(response.parsed_body.pluck('id')).to eq([members.min_by(&:id).id.to_s])
    end

    it 'returns all visible members for limit=0 without an implicit order', :aggregate_failures do
      suspended = Fabricate(:account, suspended_at: Time.current)
      user.account.follow!(suspended)
      list.add_members!(suspended)

      get "/api/v1/lists/#{list.id}/accounts", headers: headers, params: { limit: 0 }

      expect(response).to have_http_status(200)
      expect(response.parsed_body.pluck('id')).to match_array(members.map { |item| item.id.to_s })
    end

    it 'serializes member profile fields and preloaded statistics from the joined read', :aggregate_failures do
      member = Fabricate(:remote_account, fields: [{ 'name' => 'Profile', 'value' => 'Member' }])
      user.account.follow!(member)
      list.add_members!(member)
      member.account_stat.update!(followers_count: 42)

      events = capture_notifications('sql.qsql') do
        get "/api/v1/lists/#{list.id}/accounts", headers: headers, params: { limit: 1 }
      end

      expect(response).to have_http_status(200)
      expect(response.parsed_body.sole).to include(
        'id' => member.id.to_s,
        'followers_count' => 42,
        'fields' => [a_hash_including('name' => 'Profile', 'value' => 'Member')]
      )
      expect(events.map { |event| event.payload[:label] }).to include('ListQueries::MemberPage')
    end

    it 'returns an empty page for a non-numeric cursor', :aggregate_failures do
      get "/api/v1/lists/#{list.id}/accounts", headers: headers, params: { max_id: 'abc' }

      expect(response).to have_http_status(200)
      expect(response.parsed_body).to be_empty
    end

    it 'returns not found for a foreign list', :aggregate_failures do
      foreign = Lists::List.create!(Fabricate(:account), title: 'foreign')

      get "/api/v1/lists/#{foreign.id}/accounts", headers: headers

      expect(response).to have_http_status(404)
      expect(response.parsed_body).to eq('error' => 'Record not found')
    end
  end

  describe 'GET /api/v1/accounts/:id/lists' do
    it 'returns owned lists containing the target account, including pending follows', :aggregate_failures do
      pending_member = Fabricate(:account)
      fabricate_follow_request(account: user.account, target_account: pending_member)
      list.add_members!(pending_member)
      Lists::List.create!(user.account, title: 'without target')

      get "/api/v1/accounts/#{pending_member.id}/lists", headers: headers

      expect(response).to have_http_status(200)
      expect(response.parsed_body.pluck('id')).to eq([list.id.to_s])
    end

    it 'returns an empty array for a suspended target', :aggregate_failures do
      target = members.first
      target.update!(suspended_at: Time.current)

      get "/api/v1/accounts/#{target.id}/lists", headers: headers

      expect(response).to have_http_status(200)
      expect(response.parsed_body).to eq([])
    end
  end
end
