# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Doorkeeper::AccessToken, :clean_committed_records, use_transactional_tests: false do
  describe '#application for a quote create' do
    let(:model) { Doorkeeper::Application }
    let(:lookup) { DoorkeeperQueries::ApplicationQueries::Find }
    let(:application) { Fabricate(:application, name: 'Application – original', confidential: false) }
    let(:token) { Fabricate(:accessible_access_token, application:) }

    def fresh_token(app_id = application.id)
      described_class.instantiate(token.attributes.merge('application_id' => app_id))
    end

    before do
      token
      allow(lookup).to receive(:call).and_call_original
    end

    it 'loads the exact application once by its bound ID, independently of other lookups', :aggregate_failures do
      unrelated = Fabricate(:application)
      model.find(unrelated.id)
      owner = fresh_token

      loaded = owner.application
      expect(loaded.attributes).to eq(application.attributes)
      expect(owner.application).to equal(loaded)
      expect(lookup).to have_received(:call).with(anything, id: application.id).once
    end

    it 'does not return an old snapshot when the application ID changes', :aggregate_failures do
      owner = fresh_token
      other = Fabricate(:application)
      expect(owner.application.id).to eq(application.id)
      owner.application_id = other.id
      expect(owner.application.id).to eq(other.id)
      owner.application_id = nil
      expect(owner.application).to be_nil
      owner.reload
      expect(owner.application.id).to eq(application.id)
    end

    it 'retains a loaded token snapshot but sees a committed change on a fresh token', :aggregate_failures do
      original_name = application.name
      loaded_owner = fresh_token
      expect(loaded_owner.application.name).to eq(original_name)
      on_separate_database_connection(model) { application.update!(name: 'Changed elsewhere') }

      expect(loaded_owner.application.name).to eq(original_name)
      expect(fresh_token.application.name).to eq('Changed elsewhere')
      expect(lookup).to have_received(:call).with(anything, id: application.id).twice
    end

    it 'records a lookup miss on the owning token without leaking that miss to later requests', :aggregate_failures do
      id = -application.id
      missing_owner = fresh_token(id)
      expect(missing_owner.application).to be_nil
      expect(lookup).to have_received(:call).with(anything, id:).once
      on_separate_database_connection(model) { Fabricate(:application, id:) }

      expect(missing_owner.application).to be_nil
      expect(fresh_token(id).application.id).to eq(id)
      expect(lookup).to have_received(:call).with(anything, id:).twice
    end

    it 'uses the caller transaction for a fresh application read, including rolled-back writes', :aggregate_failures do
      model.transaction do
        model.find(application.id).update!(name: 'Uncommitted name')

        expect(fresh_token.application.name).to eq('Uncommitted name')
        raise Mastodon::Persistence::Rollback
      end

      expect(fresh_token.application.name).to eq(application.name)
    end

    it 'does not share the application with a token lacking an application ID', :aggregate_failures do
      expect(fresh_token.application.id).to eq(application.id)
      expect(fresh_token(nil).application).to be_nil
      expect(lookup).to have_received(:call).once
    end
  end
end
