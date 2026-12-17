# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed trending link authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:statuses'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    Setting.trends = true
    UserRole.everyone
  end

  it 'retains viewer-specific attribution and approved-only ranking without requiring extra scopes', :aggregate_failures do
    card = Fabricate(:preview_card, language: 'en', unverified_author_account_id: user.account_id)
    other = Fabricate(:preview_card, language: 'en')
    PreviewCardTrend.create!(preview_card: card, allowed: true, language: 'en', score: 1)
    PreviewCardTrend.create!(preview_card: other, allowed: false, language: 'en', score: 2)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    get_trending_links('?limit=20')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to contain_exactly(include(url: card.url, missing_attribution: true))
    expect(response.headers['Cache-Control']).not_to include('public')
  end

  it 'leaves an explicit locale and extra query field on the normal path' do
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    get_trending_links('?limit=20&lang=fr')

    expect(response).to have_http_status(:ok)
  end

  def get_trending_links(query)
    path = "/api/v1/trends/links#{query}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
