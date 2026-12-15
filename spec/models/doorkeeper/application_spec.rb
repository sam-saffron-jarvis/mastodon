# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Doorkeeper::Application do
  describe '#created_users' do
    it 'returns only the users registered through this application' do
      application = Fabricate(:application)
      registered_user = Fabricate(:user, created_by_application: application)
      Fabricate(:user, created_by_application_id: Fabricate(:application).id)
      Fabricate(:user)

      expect(registered_user.reload.created_by_application).to eq(application)
      expect(application.reload.created_users).to contain_exactly(registered_user)
    end

    it 'keeps the registered user when the originating application is deleted' do
      application = Fabricate(:application)
      registered_user = Fabricate(:user, created_by_application: application)

      expect { application.destroy! }
        .to change { registered_user.reload.created_by_application_id }.from(application.id).to(nil)
      expect(registered_user.created_by_application).to be_nil
    end
  end

  describe 'Validations' do
    subject { Fabricate :application }

    it { is_expected.to validate_presence_of(:name) }
    it { is_expected.to validate_presence_of(:uid) }

    it { is_expected.to validate_length_of(:name).is_at_most(described_class::APP_NAME_LIMIT) }
    it { is_expected.to validate_length_of(:redirect_uri).is_at_most(described_class::APP_REDIRECT_URI_LIMIT) }
    it { is_expected.to validate_length_of(:website).is_at_most(described_class::APP_WEBSITE_LIMIT) }
  end

  describe '#redirect_uris' do
    subject { Fabricate.build(:application, redirect_uri:).redirect_uris }

    context 'with single value' do
      let(:redirect_uri) { 'https://test.example/one' }

      it { is_expected.to be_an(Array).and(eq(['https://test.example/one'])) }
    end

    context 'with multiple values' do
      let(:redirect_uri) { "https://test.example/one\nhttps://test.example/two" }

      it { is_expected.to be_an(Array).and(eq(['https://test.example/one', 'https://test.example/two'])) }
    end
  end

  describe '#confirmation_redirect_uri' do
    subject { Fabricate.build(:application, redirect_uri:).confirmation_redirect_uri }

    context 'with single value' do
      let(:redirect_uri) { 'https://test.example/one    ' }

      it { is_expected.to eq('https://test.example/one') }
    end

    context 'with multiple values' do
      let(:redirect_uri) { "https://test.example/one     \nhttps://test.example/two           " }

      it { is_expected.to eq('https://test.example/one') }
    end
  end
end
