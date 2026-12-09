# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native admin federation domain reads' do
  include_context 'with API authentication', user_fabricator: :admin_user, oauth_scopes: 'admin:read'

  def get_index(params, native:)
    request_headers = headers.merge('Accept' => 'application/json')
    request_headers['X-Qsql-Native'] = '1' if native
    get '/api/v1/admin/domain_allows', headers: request_headers, params: params
    [response.status, response.body, response.headers.slice('Link', 'Content-Type', 'Cache-Control', 'Vary')]
  end

  let!(:rows) { Fabricate.times(6, :domain_allow) }

  # The endpoint used to switch between an opt-in native page and the
  # ActiveRecord page. Only the native path remains, so both requests must be
  # byte-identical and the header must no longer select anything.
  it 'returns identical bytes and cursor links on descending and forward pages', :aggregate_failures do
    [
      { limit: 3 },
      { limit: 2, since_id: rows[0].id, max_id: rows[5].id },
      { limit: 2, min_id: rows[1].id, max_id: rows[5].id, since_id: rows[5].id },
      { min_id: rows[5].id },
    ].each do |params|
      plain = get_index(params, native: false)
      expect(plain.first).to eq(200)
      expect(get_index(params, native: true)).to eq plain
    end
  end

  it 'returns the stock body and link for a page' do
    status, body, request_headers = get_index({ limit: 2 }, native: false)

    expect(status).to eq 200
    expect(JSON.parse(body).pluck('id')).to eq [rows[5].id.to_s, rows[4].id.to_s]
    expect(JSON.parse(body).pluck('domain')).to eq [rows[5].domain, rows[4].domain]
    expect(request_headers['Link']).to include("?limit=2&max_id=#{rows[4].id}>; rel=\"next\"")
    expect(request_headers['Link']).to include("?limit=2&min_id=#{rows[5].id}>; rel=\"prev\"")
  end

  it 'ignores an empty cursor instead of switching implementations' do
    plain = get_index({ max_id: '', limit: 2 }, native: false)
    expect(plain.first).to eq 200
    expect(get_index({ max_id: '', limit: 2 }, native: true)).to eq plain

    status, body, = get_index({ max_id: '', limit: 2 }, native: false)
    expect(status).to eq 200
    expect(JSON.parse(body).pluck('id')).to eq [rows[5].id.to_s, rows[4].id.to_s]
  end
end
