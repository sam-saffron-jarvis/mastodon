# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountLifecycle::Discoverability, feature: :fasp do
  describe '#create' do
    let(:discoverable_attributes) do
      Fabricate.attributes_for(:account).except('user_id')
    end
    let(:undiscoverable_attributes) do
      discoverable_attributes.merge('discoverable' => false)
    end

    context 'when account is discoverable' do
      it 'queues a job to notify provider' do
        Account.create(discoverable_attributes)

        expect(Fasp::AnnounceAccountLifecycleEventWorker).to have_enqueued_sidekiq_job
      end
    end

    context 'when account is not discoverable' do
      it 'does not queue a job' do
        Account.create(undiscoverable_attributes)

        expect(Fasp::AnnounceAccountLifecycleEventWorker).to_not have_enqueued_sidekiq_job
      end
    end
  end

  describe '#update' do
    before do
      # Create account and clear sidekiq queue so we only catch
      # jobs queued as part of the update
      account
      Sidekiq::Worker.clear_all
    end

    context 'when account is discoverable' do
      let(:account) { Fabricate(:account, domain: 'example.com') }

      it 'queues a job to notify provider when the touch commits' do
        uri = ActivityPub::TagManager.instance.uri_for(account)

        expect { account.touch }.to enqueue_sidekiq_job(Fasp::AnnounceAccountLifecycleEventWorker).with(uri, 'update')
      end

      it 'does not announce a profile change or touch that rolls back' do
        Account.transaction(requires_new: true) do
          account.update!(display_name: 'Not committed')
          account.touch
          raise Mastodon::Persistence::Rollback
        end

        expect(Fasp::AnnounceAccountLifecycleEventWorker).to_not have_enqueued_sidekiq_job
        expect(account.reload.display_name).not_to eq('Not committed')
      end
    end

    context 'when account was discoverable before' do
      let(:account) { Fabricate(:account, domain: 'example.com') }

      it 'queues a job to notify provider' do
        expect do
          account.update(discoverable: false)
        end.to enqueue_sidekiq_job(Fasp::AnnounceAccountLifecycleEventWorker)
      end
    end

    context 'when account has not been discoverable' do
      let(:account) { Fabricate(:account, domain: 'example.com', discoverable: false) }

      it 'does not queue a job' do
        expect { account.touch }.to_not enqueue_sidekiq_job(Fasp::AnnounceAccountLifecycleEventWorker)
      end
    end
  end

  describe '#destroy' do
    context 'when account is discoverable' do
      let(:account) { Fabricate(:account, domain: 'example.com') }

      it 'queues a delete event with the actor URI' do
        uri = ActivityPub::TagManager.instance.uri_for(account)

        expect { AccountLifecycle::Remove.call(account) }.to enqueue_sidekiq_job(Fasp::AnnounceAccountLifecycleEventWorker).with(uri, 'delete')
      end

      it 'does not announce a removal that rolls back' do
        id = account.id
        Sidekiq::Worker.clear_all
        Account.transaction(requires_new: true) do
          AccountLifecycle::Remove.call(account)
          raise Mastodon::Persistence::Rollback
        end

        expect(Account.exists?(id)).to be true
        expect(Fasp::AnnounceAccountLifecycleEventWorker).not_to have_enqueued_sidekiq_job
      end
    end

    context 'when account is not discoverable' do
      let(:account) { Fabricate(:account, domain: 'example.com', discoverable: false) }

      it 'does not queue a job' do
        expect { account.destroy }.to_not enqueue_sidekiq_job(Fasp::AnnounceAccountLifecycleEventWorker)
      end
    end
  end
end
