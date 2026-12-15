# frozen_string_literal: true

require 'rails_helper'

RSpec.describe User do
  let!(:user) { Fabricate(:user, account_attributes: { username: 'MixedCaseName' }) }

  describe '.ldap_get_user' do
    before do
      allow(Devise).to receive_messages(ldap_uid: 'uid', ldap_uid_conversion_enabled: false)
    end

    it 'looks up the existing owner case-insensitively without creating a user' do
      expect(described_class.ldap_get_user(uid: ['mixedcasename'])).to eq(user)
    end
  end

  describe '.pam_get_user' do
    before do
      allow(Devise).to receive(:check_at_sign).and_return(true)
    end

    it 'looks up a username verbatim and uses the email lookup for an address' do
      expect(described_class.pam_get_user(email: user.account.username)).to eq(user)
      expect(described_class.pam_get_user(email: user.email.upcase)).to eq(user)
    end
  end
end
