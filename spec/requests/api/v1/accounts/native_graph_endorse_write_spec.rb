# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Relationship endorse write', use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:accounts'

  let!(:user) { Fabricate(:user) }
  let!(:target) { Fabricate(:remote_account) }
  let(:reverse_key) { ['relationships', target.id, user.account_id] }

  after do
    Account.by_ids([user.account_id, target.id]).each(&:delete)
  end

  it 'creates one pin for a followed account and preserves the duplicate no-op', :aggregate_failures do
    follow = user.account.follow!(target)
    Rails.cache.write(reverse_key, :cached)
    endorse
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(following: true, endorsed: true)
    expect(Rails.cache.read(reverse_key)).to be_nil
    pin = AccountPin.find_pair(user.account_id, target.id)
    expect(pin).to be_persisted
    stock_body = response.parsed_body

    Rails.cache.write(reverse_key, :cached)
    endorse
    expect(response.parsed_body).to eq(stock_body)
    expect(AccountPin.find_pair(user.account_id, target.id)).to eq(pin)
    expect(Rails.cache.read(reverse_key)).to eq(:cached)

    # Stock find-or-create does not revalidate a pre-existing pin.
    follow.delete
    endorse
    expect(response.parsed_body).to include(endorsed: true)
    expect(AccountPin.find_pair(user.account_id, target.id)).to eq(pin)
  end

  it 'defers the unfollowed target rejection to the real model validation', :aggregate_failures do
    endorse(legacy_header: false)
    expect(response).to have_http_status(422)
    stock_body = response.parsed_body
    endorse
    expect(response).to have_http_status(422)
    expect(response.parsed_body).to eq(stock_body)
    expect(AccountPin.find_pair(user.account_id, target.id)).to be_nil
  end

  def endorse(legacy_header: true)
    request_headers = legacy_header ? headers.merge('X-Qsql-Write' => '1') : headers
    post "/api/v1/accounts/#{target.id}/endorse", headers: request_headers
  end
end
