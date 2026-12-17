# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Doorkeeper::Application do
  it 'pages newest first within a user, not another owner type with the same ID', :aggregate_failures do
    owner = Fabricate(:user)
    first = Fabricate(:application, owner:)
    second = Fabricate(:application, owner:)
    unrelated = Fabricate(:application, owner_id: owner.id, owner_type: 'Account')
    Fabricate(:application, owner: Fabricate(:user))

    page = described_class.owned_page(owner.id, page: '2', limit: 1)
    expect(page.total_count).to eq(2)
    expect(page.map(&:id)).to eq([first.id])
    expect(described_class.find_owned!(owner.id, second.id.to_s).id).to eq(second.id)
    [unrelated.id, nil, 'n/a', 2**63].each do |id|
      expect { described_class.find_owned!(owner.id, id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
    end
  end

  it 'preserves a concurrent scope edit when saving unrelated application settings', :aggregate_failures do
    application = Fabricate(:application, scopes: 'read write')
    stale = described_class.find(application.id)
    application.update!(scopes: 'read')
    expect(application).to be_scopes_previously_changed

    stale.update!(name: 'Renamed application')

    expect(stale).not_to be_scopes_previously_changed
    expect(application.reload.name).to eq('Renamed application')
    expect(application.scopes.to_s).to eq('read')
  end

  it 'keeps historical OAuth scope changes batched on migration-local records', :aggregate_failures do
    require Rails.root.join('db/post_migrate/20240603195202_change_read_me_scope_to_profile')
    migration = ChangeReadMeScopeToProfile.new
    app = Fabricate(:application, scopes: 'profile write')
    token = Fabricate(:access_token, application: app, scopes: 'profile read')
    untouched = Fabricate(:access_token, application: app, scopes: 'write')

    migration.down
    expect(app.reload.scopes.to_s).to eq('read:me write')
    expect(token.reload.scopes.to_s).to eq('read:me read')
    migration.up
    expect(app.reload.scopes.to_s).to eq('profile write')
    expect(token.reload.scopes.to_s).to eq('profile read')
    expect(untouched.reload.scopes.to_s).to eq('write')
  end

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
