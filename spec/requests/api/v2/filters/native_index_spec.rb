# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Filter index' do
  include_context 'with API authentication', oauth_scopes: 'read:filters'

  it 'renders only the owner’s filters, including expired filters and nested rules', :aggregate_failures do
    filter = Fabricate(:custom_filter, account: user.account, expires_at: 1.day.ago)
    keyword = Fabricate(:custom_filter_keyword, custom_filter: filter)
    rule = Fabricate(:custom_filter_status, custom_filter: filter)
    Fabricate(:custom_filter)

    get_filters

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to contain_exactly(include(id: filter.id.to_s, expires_at: be_present,
                                                            keywords: [include(id: keyword.id.to_s)], statuses: [include(id: rule.id.to_s)]))
  end

  it 'ignores unused query parameters and does not widen owner scope', :aggregate_failures do
    other = Fabricate(:custom_filter)
    get_filters("?unused=1&account_id=#{other.account_id}")

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to be_empty
  end

  def get_filters(query = '')
    url = "/api/v2/filters#{query}"
    request_headers = headers
    get url, headers: request_headers, env: { 'REQUEST_URI' => url }
  end
end
