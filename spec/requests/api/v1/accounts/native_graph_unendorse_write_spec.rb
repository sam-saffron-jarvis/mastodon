# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native graph unendorse write', use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:accounts'

  let!(:user) { Fabricate(:user) }
  let!(:target) { Fabricate(:remote_account) }
  let!(:other_user) { Fabricate(:user) }
  let(:pins) { AccountPin.where(account: user.account, target_account: target) }
  let(:reverse_key) { ['relationships', target.id, user.account_id] }

  around do |example|
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') { example.run }
  end

  after do
    Account.where(id: [user.account_id, other_user.account_id, target.id]).delete_all
  end

  it 'removes only the actor’s pin, invalidates the cache on deletion and otherwise does nothing', :aggregate_failures do
    user.account.follow!(target)
    other_user.account.follow!(target)
    pins.create!
    other_pin = AccountPin.create!(account: other_user.account, target_account: target)
    Rails.cache.write(reverse_key, :cached)

    expect(unendorse).to include(endpoint: :account_unendorse, path: :native)
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(following: true, endorsed: false)
    expect(Rails.cache.read(reverse_key)).to be_nil
    expect(pins).to_not exist
    expect(AccountPin.exists?(other_pin.id)).to be(true)

    Rails.cache.write(reverse_key, :cached)
    expect(unendorse).to include(path: :native)
    expect(response.parsed_body).to include(endorsed: false)
    expect(Rails.cache.read(reverse_key)).to eq(:cached)
  end

  def unendorse
    capture_notifications('native.write_spike') do
      post "/api/v1/accounts/#{target.id}/unendorse", headers: headers.merge('X-Qsql-Write' => '1')
    end.sole.payload
  end
end
