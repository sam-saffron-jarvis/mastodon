# frozen_string_literal: true

require 'rails_helper'

RSpec.describe WebfingerResource do
  it 'resolves the instance actor under a historical local username' do
    username = 'historicalhostname'
    instance_actor = Account.representative
    instance_actor.update_column(:username, username)

    resource = "acct:#{username}@#{Rails.configuration.x.local_domain}"
    expect(described_class.new(resource).account).to eq(instance_actor)
  end
end
