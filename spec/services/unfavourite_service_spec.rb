# frozen_string_literal: true

require 'rails_helper'

RSpec.describe UnfavouriteService do
  describe '#call' do
    context 'with a favourited status' do
      let(:status) { Fabricate(:status, account: account) }
      let!(:favourite) { Fabricate(:favourite, status: status) }

      context 'when the status account is local' do
        let(:account) { Fabricate(:account, domain: nil) }

        it 'destroys the favourite' do
          subject.call(favourite.account, status)

          expect(FavouriteRepository.fetch_entry(favourite.id)).to be_nil
        end
      end

      context 'when the status account is a remote activitypub account' do
        let(:account) { Fabricate(:account, domain: 'host.example', protocol: :activitypub) }

        it 'destroys the favourite and sends a notification' do
          subject.call(favourite.account, status)

          expect(FavouriteRepository.fetch_entry(favourite.id)).to be_nil
          expect(ActivityPub::DeliveryWorker)
            .to have_enqueued_sidekiq_job(anything, favourite.account.id, status.account.inbox_url)
        end
      end
    end
  end

  context 'with committed remote favourites', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    let(:author) { Fabricate(:remote_account, protocol: :activitypub) }
    let(:status) { Fabricate(:status, account: author) }
    let(:actor) { Fabricate(:account) }
    let(:favourite) { Fabricate(:favourite, account: actor, status: status) }

    it 'uses a single locked lookup for the actor and status, preserving another actor’s favourite', :aggregate_failures do
      other = Fabricate(:favourite, status: status)
      id = favourite.id
      expect(Favourites::Queries::Find).not_to receive(:call)
      expect(Favourites::Queries::Lock).to receive(:call).with(anything, account_id: actor.id, status_id: status.id, id: nil).once.and_call_original

      expect(subject.call(actor, status)).to have_attributes(id:, account_id: actor.id, status_id: status.id)
      expect(FavouriteRepository.fetch_entry(id)).to be_nil
      expect(FavouriteRepository.fetch_entry(other.id)).to be_present
      expect(status.reload.favourites_count).to eq(1)
    end

    it 'rolls back the dependent removal and count without delivering Undo', :aggregate_failures do
      notification = Fabricate(:notification, account: actor, activity: favourite, type: :favourite)

      ApplicationRecord.transaction do
        expect(subject.call(actor, status).id).to eq(favourite.id)
        expect(FavouriteRepository.fetch_entry(favourite.id)).to be_nil
        expect(Notifications.exists?(notification.id)).to be(false)
        expect(status.favourites_count).to eq(0)
        expect(ActivityPub::DeliveryWorker.jobs).to be_empty
        raise Mastodon::Persistence::Rollback
      end

      expect(FavouriteRepository.fetch_entry(favourite.id)).to be_present
      expect(Notifications.exists?(notification.id)).to be(true)
      expect(status.favourites_count).to eq(1)
      expect(ActivityPub::DeliveryWorker.jobs).to be_empty
    end

    it 'still removes the favourite if its notification was dismissed after lookup' do
      notification = Fabricate(:notification, account: actor, activity: favourite, type: :favourite)
      allow(Notifications).to receive(:for_activity).and_wrap_original do |lookup, entry|
        lookup.call(entry).tap { NotificationInbox.dismiss(actor.id, notification.id) }
      end

      expect(subject.call(actor, status).id).to eq(favourite.id)
      expect(FavouriteRepository.fetch_entry(favourite.id)).to be_nil
      expect(Notifications.exists?(notification.id)).to be(false)
      expect(status.reload.favourites_count).to eq(0)
    end

    it 'does not delete the favourite when dependent destruction fails on the standalone writer', :aggregate_failures do
      notification = Fabricate(:notification, account: actor, activity: favourite, type: :favourite)
      expect(Notifications).to receive(:for_activity).with(have_attributes(id: favourite.id)).once.and_return(notification)
      expect(NotificationDelivery::Removal).to receive(:one).with(id: notification.id, account_id: notification.account_id, missing_ok: true).once.and_wrap_original do |one, **binds|
        one.call(**binds)
        false
      end
      expect(Favourites::Queries::Delete).not_to receive(:call)

      with_standalone_writer do
        expect { subject.call(actor, status) }.to raise_error(Mastodon::Persistence::RecordNotDestroyed) do |error|
          expect(error.record).to eq(notification)
        end
      end

      expect(FavouriteRepository.fetch_entry(favourite.id)).to be_present
      expect(Notifications.exists?(notification.id)).to be(true)
      expect(status.reload.favourites_count).to eq(1)
      expect(ActivityPub::DeliveryWorker.jobs).to be_empty
    end

    it 'does not publish or replay an unfavourite after an unknown standalone commit', :aggregate_failures do
      notification = Fabricate(:notification, account: actor, activity: favourite, type: :favourite)
      expect(Favourites::Queries::Delete).to receive(:call).once.and_call_original

      with_standalone_writer do |source|
        source.with do |db|
          expect(db).to receive(:transaction).once.and_wrap_original do |commit, &writes|
            commit.call(&writes)
            raise Mastodon::Persistence::ConnectionFailed, 'lost standalone unfavourite COMMIT acknowledgement'
          end

          expect { subject.call(actor, status) }
            .to raise_error(Mastodon::Persistence::ConnectionFailed, 'lost standalone unfavourite COMMIT acknowledgement')
        end
      end

      expect(FavouriteRepository.fetch_entry(favourite.id)).to be_nil
      expect(Notifications.exists?(notification.id)).to be(false)
      expect(status.reload.favourites_count).to eq(0)
      expect { subject.call(actor, status) }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(ActivityPub::DeliveryWorker.jobs).to be_empty
    end

    it 'does not repeat the delete or issue Undo if the commit reply is lost', :aggregate_failures do
      id = favourite.id
      expect(Favourites::Queries::Delete).to receive(:call).once.and_wrap_original do |delete, db, **binds|
        delete.call(db, **binds).tap do
          connection = ApplicationRecord.connection_pool.active_connection
          allow(connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
            commit.call
            raise Mastodon::Persistence::ConnectionFailed, 'lost unfavourite COMMIT acknowledgement'
          end
        end
      end

      expect { subject.call(actor, status) }.to raise_error(Mastodon::Persistence::ConnectionFailed, 'lost unfavourite COMMIT acknowledgement')

      expect(FavouriteRepository.fetch_entry(id)).to be_nil
      expect(status.reload.favourites_count).to eq(0)
      expect do
        UnfavouriteWorker.new.perform(actor.id, status.id)
      end.not_to change(ActivityPub::DeliveryWorker.jobs, :size)
      expect(ActivityPub::DeliveryWorker.jobs).to be_empty
    end
  end

  it 'invalidates cleanup progress for an owned status only when its favourite is removed' do
    owner = Fabricate(:account)
    status = Fabricate(:status, account: owner)
    policy = AccountStatusesCleanupPolicy.create!(account: owner, keep_self_fav: true)
    last_inspected = status.id + 10
    policy.record_last_inspected(last_inspected)
    other_favourite = Fabricate(:favourite, status: status)
    self_favourite = Fabricate(:favourite, account: owner, status: status)

    expect { subject.call(other_favourite.account, status) }.not_to change(policy, :last_inspected)
    expect { subject.call(self_favourite.account, status) }.to change(policy, :last_inspected).from(last_inspected).to(status.id)
  end

end
