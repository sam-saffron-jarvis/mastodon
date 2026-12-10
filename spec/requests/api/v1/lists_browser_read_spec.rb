# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Direct browser list index', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:lists'
  include_context 'with direct browser index reads'

  let(:browser_path) { '/api/v1/lists' }
  let(:browser_gate) { :lists_index_request? }

  it 'returns the same owned summaries and headers without Active Record events or a checkout', :aggregate_failures do
    list = Fabricate(:list, account: user.account, title: 'Café 🐘', replies_policy: :none, exclusive: true)
    Fabricate(:list, title: 'Not owned by the viewer')
    stock = browser_read(stock: true)

    actual = nil
    events, checkouts = observe_browser_read { actual = browser_read }

    expect(actual).to eq(stock)
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq('application/json')
    expect(response.headers['Cache-Control']).to include('private', 'no-store')
    expect(response.headers['Vary']).to include('Authorization')
    expect(response.parsed_body).to eq([{
      'id' => list.id.to_s, 'title' => 'Café 🐘', 'replies_policy' => 'none', 'exclusive' => true,
    }])
    expect(qsql_labels(events)).to eq(%w(NativeApiAuthQueries::RequestToken NativeApiAuthQueries::StatusCreateOwner ListQueries::OwnedSummaries))
    expect(events.map(&:name).uniq).to eq(['sql.qsql'])
    expect(checkouts).to be_empty
  end

  it 'uses the current Rails transaction for owned summaries inside a transaction', :aggregate_failures do
    ApplicationRecord.transaction do
      list = Fabricate(:list, account: user.account)
      events = browser_read_events { browser_read(release: false) }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck('id')).to eq([list.id.to_s])
      expect(qsql_labels(events)).to eq(['ListQueries::OwnedSummaries'])
      raise ActiveRecord::Rollback
    end
  end

  it 'does not extend the candidate to query variants or cookie requests', :aggregate_failures do
    query_events = browser_read_events { browser_read("#{browser_path}?format=json") }
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq([])
    expect(qsql_labels(query_events)).to eq(['ListQueries::OwnedSummaries'])

    cookie_events = browser_read_events { browser_read(request_headers: headers.merge('Cookie' => 'other=present')) }
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq([])
    expect(qsql_labels(cookie_events)).to eq(['ListQueries::OwnedSummaries'])
  end

  it 'observes a same-request cache invalidation before claiming the token snapshot', :aggregate_failures do
    revoke_after_rack_authentication

    events = browser_read_events { browser_read }
    expect(response).to have_http_status(:unauthorized)
    expect(qsql_labels(events)).to eq(%w(NativeApiAuthQueries::RequestToken))
  end
end
