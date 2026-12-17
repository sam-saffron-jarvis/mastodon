# frozen_string_literal: true

require 'rails_helper'

RSpec.describe User do
  let!(:user) { Fabricate(:user, account_attributes: { username: 'MixedCaseName' }) }

  describe '.authenticate_with_ldap' do
    let(:ldap) { instance_double(Net::LDAP) }
    let(:base) { 'dc=example,dc=com' }

    before do
      allow(Devise).to receive_messages(
        ldap_uid: 'uid', ldap_mail: 'mail', ldap_base: base,
        ldap_uid_conversion_enabled: false,
        ldap_search_filter: '(|(%<uid>s=%<email>s)(%<mail>s=%<email>s))'
      )
      allow(Net::LDAP).to receive(:new).and_return(ldap)
    end

    it 'returns the existing user for a case-insensitive bound username' do
      allow(ldap).to receive(:bind_as).with(base:, filter: '(|(uid=mixedcasename)(mail=mixedcasename))', password: 'secret')
                                     .and_return([{ uid: ['mixedcasename'] }])

      expect(described_class.authenticate_with_ldap(email: 'mixedcasename', password: 'secret')).to eq(user)
    end

    it 'provisions a confirmed external account after a successful bind', :aggregate_failures do
      allow(Devise).to receive_messages(ldap_uid_conversion_enabled: true, ldap_uid_conversion_search: '-', ldap_uid_conversion_replace: '_')
      allow(ldap).to receive(:bind_as).and_return([{ uid: ['new-user'], mail: ['external@example.com'] }])

      record = described_class.authenticate_with_ldap(email: 'new-user', password: 'secret')

      expect(record).to be_persisted.and be_confirmed.and be_external
      expect(record.account.username).to eq('new_user')
      expect(record.email).to eq('external@example.com')
    end

    it 'neither returns nor provisions a user when the bind fails' do
      allow(ldap).to receive(:bind_as).and_return(false)

      expect { expect(described_class.authenticate_with_ldap(email: user.email, password: 'wrong')).to be_nil }
        .not_to change(described_class, :count)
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
