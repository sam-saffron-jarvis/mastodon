# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native graph endorse write', use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:accounts'

  let!(:user) { Fabricate(:user) }
  let!(:target) { Fabricate(:remote_account) }
  let(:pins) { AccountPin.where(account: user.account, target_account: target) }
  let(:reverse_key) { ['relationships', target.id, user.account_id] }

  around do |example|
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') { example.run }
  end

  after do
    Account.where(id: [user.account_id, target.id]).delete_all
  end

  it 'creates one pin for a followed account and preserves the duplicate no-op', :aggregate_failures do
    follow = user.account.follow!(target)
    Rails.cache.write(reverse_key, :cached)
    expect(endorse).to include(endpoint: :account_endorse, path: :native)
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(following: true, endorsed: true)
    expect(Rails.cache.read(reverse_key)).to be_nil
    pin = pins.sole
    stock_body = response.parsed_body

    Rails.cache.write(reverse_key, :cached)
    expect(endorse).to include(path: :native)
    expect(response.parsed_body).to eq(stock_body)
    expect(pins.sole).to eq(pin)
    expect(Rails.cache.read(reverse_key)).to eq(:cached)

    # Stock find-or-create does not revalidate a pre-existing pin.
    follow.delete
    expect(endorse).to include(path: :native)
    expect(response.parsed_body).to include(endorsed: true)
    expect(pins.sole).to eq(pin)
  end

  it 'defers the unfollowed target rejection to the real model validation', :aggregate_failures do
    expect(endorse(opt_in: false)).to be_nil
    expect(response).to have_http_status(422)
    stock_body = response.parsed_body
    expect(endorse).to include(path: :stock)
    expect(response).to have_http_status(422)
    expect(response.parsed_body).to eq(stock_body)
    expect(pins).to_not exist
  end

  def endorse(opt_in: true)
    request_headers = opt_in ? headers.merge('X-Qsql-Write' => '1') : headers
    events = capture_notifications('native.write_spike') do
      post "/api/v1/accounts/#{target.id}/endorse", headers: request_headers
    end
    events.sole.payload unless events.empty?
  end
end
