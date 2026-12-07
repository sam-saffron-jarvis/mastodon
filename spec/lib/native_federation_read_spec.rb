# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NativeFederationRead do
  describe '.local_actor' do
    it 'defers to stock when a legacy username resolves to the instance actor' do
      username = 'historicalhostname'
      instance_actor = Account.representative
      instance_actor.update_column(:username, username)

      expect(Account.find_local!(username)).to eq(instance_actor)
      expect(described_class.local_actor(username, username: true)).to be_nil
    end
  end
end
