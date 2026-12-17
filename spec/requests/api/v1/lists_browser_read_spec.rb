# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Owned list index', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:lists'

  let(:path) { '/api/v1/lists' }

  it 'returns only owned summaries in one named query', :aggregate_failures do
    list = Fabricate(:list, account: user.account, title: 'Café 🐘', replies_policy: :none, exclusive: true)
    Fabricate(:list, title: 'Not owned by the viewer')

    labels = queries { get path, headers: headers }

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq('application/json')
    expect(response.headers['Cache-Control']).to include('private', 'no-store')
    expect(response.headers['Vary']).to include('Authorization')
    expect(response.parsed_body).to eq([{
      'id' => list.id.to_s, 'title' => 'Café 🐘', 'replies_policy' => 'none', 'exclusive' => true,
    }])
    expect(labels.count('ListQueries::OwnedSummaries')).to eq(1)
  end

  it 'uses the current transaction to read owned summaries', :aggregate_failures do
    auth_headers = headers
    ApplicationRecord.transaction do
      list = Fabricate(:list, account: user.account)
      labels = queries { get path, headers: auth_headers }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck(:id)).to eq([list.id.to_s])
      expect(labels.count('ListQueries::OwnedSummaries')).to eq(1)
      raise ActiveRecord::Rollback
    end
  end

  it 'keeps authorization and the bounded summary query on query/cookie requests', :aggregate_failures do
    list = Fabricate(:list, account: user.account)
    labels = queries { get "#{path}?format=json", headers: headers.merge('Cookie' => 'other=present') }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id)).to eq([list.id.to_s])
    expect(labels.count('ListQueries::OwnedSummaries')).to eq(1)
  end

  it 'rejects an access token revoked after rate-limit classification', :aggregate_failures do
    token
    bucket = "throttle_per_token_api:#{token.id}"
    allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, key, period|
      count.call(key, period).tap do
        token.update_column(:revoked_at, Time.current) if key == bucket && token.revoked_at.nil?
      end
    end

    labels = queries { get path, headers: headers }

    expect(token.reload.revoked_at).to be_present
    expect(response).to have_http_status(:unauthorized)
    expect(labels).not_to include('ListQueries::OwnedSummaries')
  end

  def queries(&block)
    capture_notifications('sql.qsql', &block).filter_map { |event| event.payload[:label] }
  end
end
