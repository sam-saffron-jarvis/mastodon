# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed filter index', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:filters'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'renders only the owner’s filters, including expired filters and nested rules', :aggregate_failures do
    filter = Fabricate(:custom_filter, account: user.account, expires_at: 1.day.ago)
    keyword = Fabricate(:custom_filter_keyword, custom_filter: filter)
    rule = Fabricate(:custom_filter_status, custom_filter: filter)
    Fabricate(:custom_filter)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    allow(HomeTimelineDatabase).to receive(:read_status_creation).and_call_original
    expect(HomeTimelineDatabase).to receive(:read_status_creation).with(ApplicationRecord).once.and_call_original

    get_filters

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to contain_exactly(include(id: filter.id.to_s, expires_at: be_present,
                                                            keywords: [include(id: keyword.id.to_s)], statuses: [include(id: rule.id.to_s)]))
  end

  it 'leaves requests with extra query parameters on the normal path', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)
    expect(HomeTimelineDatabase).not_to receive(:read_status_creation)

    get_filters('?unused=1')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to be_empty
  end

  def get_filters(query = '')
    url = "/api/v2/filters#{query}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get url, headers: request_headers, env: { 'REQUEST_URI' => url }
  end
end
