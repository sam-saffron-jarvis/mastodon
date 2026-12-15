# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Announcement do
  describe 'Scopes' do
    context 'with published and unpublished records' do
      let!(:published) { Fabricate(:announcement, published: true) }
      let!(:unpublished) { Fabricate(:announcement, published: false, scheduled_at: 10.days.from_now) }

      describe '#unpublished' do
        it 'returns records with published false' do
          results = described_class.unpublished

          expect(results).to eq([unpublished])
        end
      end

      describe '#published' do
        it 'returns records with published true' do
          results = described_class.published

          expect(results).to eq([published])
        end
      end
    end

    context 'with timestamped announcements' do
      let!(:adam_announcement) { Fabricate(:announcement, starts_at: 100.days.ago, scheduled_at: 10.days.ago, published_at: 10.days.ago, ends_at: 5.days.from_now) }
      let!(:brenda_announcement) { Fabricate(:announcement, starts_at: 10.days.ago, scheduled_at: 100.days.ago, published_at: 10.days.ago, ends_at: 5.days.from_now) }
      let!(:clara_announcement) { Fabricate(:announcement, starts_at: 10.days.ago, scheduled_at: 10.days.ago, published_at: 100.days.ago, ends_at: 5.days.from_now) }
      let!(:darnelle_announcement) { Fabricate(:announcement, starts_at: 10.days.ago, scheduled_at: 10.days.ago, published_at: 10.days.ago, ends_at: 5.days.from_now, created_at: 100.days.ago) }

      describe '#chronological' do
        it 'orders the records correctly' do
          results = described_class.chronological

          expect(results).to eq(
            [
              adam_announcement,
              brenda_announcement,
              clara_announcement,
              darnelle_announcement,
            ]
          )
        end
      end

      describe '#reverse_chronological' do
        it 'orders the records correctly' do
          results = described_class.reverse_chronological

          expect(results).to eq(
            [
              darnelle_announcement,
              clara_announcement,
              brenda_announcement,
              adam_announcement,
            ]
          )
        end
      end
    end
  end

  describe 'Validations' do
    it { is_expected.to validate_presence_of(:text) }

    describe 'ends_at' do
      context 'when starts_at is present' do
        subject { Fabricate.build :announcement, starts_at: 1.day.ago }

        it { is_expected.to validate_presence_of(:ends_at) }
      end

      context 'when starts_at is missing' do
        subject { Fabricate.build :announcement, starts_at: nil }

        it { is_expected.to_not validate_presence_of(:ends_at) }
      end
    end

    describe 'starts_at' do
      context 'when ends_at is present' do
        subject { Fabricate.build :announcement, ends_at: 1.day.ago }

        it { is_expected.to validate_presence_of(:starts_at) }
      end

      context 'when ends_at is missing' do
        subject { Fabricate.build :announcement, ends_at: nil }

        it { is_expected.to_not validate_presence_of(:starts_at) }
      end
    end
  end

  describe '#publish!' do
    it 'publishes an unpublished record' do
      announcement = Fabricate(:announcement, published: false, scheduled_at: 10.days.from_now)

      announcement.publish!

      expect(announcement).to be_published
      expect(announcement.published_at).to_not be_nil
      expect(announcement.scheduled_at).to be_nil
    end
  end

  describe '#unpublish!' do
    it 'unpublishes a published record' do
      announcement = Fabricate(:announcement, published: true)

      announcement.unpublish!

      expect(announcement).to_not be_published
      expect(announcement.scheduled_at).to be_nil
    end
  end

  describe '#reactions' do
    context 'with announcement_reactions present' do
      let(:account_reaction_emoji) { Fabricate :custom_emoji }
      let(:other_reaction_emoji) { Fabricate :custom_emoji }
      let!(:account) { Fabricate(:account) }
      let!(:announcement) { Fabricate(:announcement) }

      before do
        Fabricate(:announcement_reaction, announcement: announcement, created_at: 10.days.ago, name: other_reaction_emoji.shortcode)
        Fabricate(:announcement_reaction, announcement: announcement, created_at: 5.days.ago, account: account, name: account_reaction_emoji.shortcode)
        Fabricate(:announcement_reaction) # For some other announcement
      end

      it 'returns the announcement reactions for the announcement' do
        results = announcement.reactions

        expect(results).to have_attributes(
          size: eq(2),
          first: have_attributes(name: other_reaction_emoji.shortcode, me: false),
          last: have_attributes(name: account_reaction_emoji.shortcode, me: false)
        )
      end

      it 'returns the announcement reactions for the announcement with `me` set correctly' do
        results = announcement.reactions(account)

        expect(results).to have_attributes(
          size: eq(2),
          first: have_attributes(name: other_reaction_emoji.shortcode, me: false),
          last: have_attributes(name: account_reaction_emoji.shortcode, me: true)
        )
      end
    end
  end

  describe '#statuses' do
    let(:announcement) { Fabricate(:announcement, status_ids: status_ids) }

    context 'with empty status_ids' do
      let(:status_ids) { nil }

      it 'returns empty array' do
        results = announcement.statuses

        expect(results).to eq([])
      end
    end

    context 'with relevant status_ids' do
      let(:status) { Fabricate(:status, visibility: :public) }
      let(:direct_status) { Fabricate(:status, visibility: :direct) }
      let(:status_ids) { [status.id, direct_status.id] }

      it 'returns public and unlisted statuses' do
        results = announcement.statuses

        expect(results).to include(status)
        expect(results).to_not include(direct_status)
      end
    end
  end

  describe 'publication visibility' do
    it 'does not resolve a scheduled row through a public lookup, even by exact ID' do
      scheduled = Fabricate(:announcement, published: false, scheduled_at: 1.day.from_now)
      expect(Announcement.find(scheduled.id)).to eq(scheduled)
      expect { Announcement.find_published!(scheduled.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
      scheduled.publish!
      expect(Announcement.find_published!(scheduled.id)).to eq(scheduled)
    end

    it 'treats IDs beyond the bigint range as absent' do
      expect { described_class.find_published!((2**63).to_s) }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(described_class.exists?(2**63)).to be(false)
    end

    it 'does not offer relation methods that accept and discard filters' do
      expect(Announcement).not_to respond_to(:find_by, :where, :unscoped)
      expect(Announcement.published).to be_an(Array)
    end
  end

  describe Announcements::AdminPage do
    it 'filters in SQL before paging, but shows the live count across pages' do
      allow(Kaminari.config).to receive(:default_per_page).and_return(1)
      older = Fabricate(:announcement, published_at: 2.days.ago, starts_at: 2.days.ago, ends_at: 1.day.from_now)
      Fabricate(:announcement, starts_at: 1.day.ago, ends_at: 1.day.from_now)
      scheduled = Fabricate(:announcement, scheduled_at: 1.day.from_now, published: false)

      page = described_class.load(filters: { published: '1' }, number: 2)
      expect(page.records.to_a).to eq([older])
      expect(page.records.total_count).to eq(2)
      expect(page.published_count).to eq(2)
      drafts = described_class.load(filters: { unpublished: '1' }, number: 1)
      expect(drafts.records.to_a).to eq([scheduled])
      expect(drafts.published_count).to eq(2)
      expect(described_class.load(filters: { published: '1', unpublished: '1' }, number: 1).records).to be_empty
    end
  end

  describe 'administrative changes' do
    it 'preserves the publication and distribution state across a stale form edit' do
      announcement = Fabricate(:announcement, scheduled_at: 1.day.from_now, published: false)
      stale = Announcement.find(announcement.id)
      announcement.publish!
      Announcements::Distribution.enqueue!(announcement.id)
      stale.edit(text: 'Corrected')

      expect(announcement.reload).to have_attributes(text: 'Corrected', published: true, scheduled_at: nil)
      expect(announcement.notification_sent_at).to be_present
      expect { stale.edit(published: false) }.to raise_error(ArgumentError)
    end

    it 'preserves changes made by another admin and does not touch an unchanged record', :aggregate_failures do
      announcement = Fabricate(:announcement, text: 'Original', scheduled_at: 1.day.from_now, published: false)
      stale = Announcement.find(announcement.id)
      rescheduled = 2.days.from_now.change(usec: 0)
      announcement.edit(scheduled_at: rescheduled)
      stale.edit(text: 'New text')

      expect(announcement.reload).to have_attributes(text: 'New text', scheduled_at: rescheduled, published: false)
      expect { announcement.edit(text: 'New text') }.not_to change { announcement.reload.updated_at }
    end

    it 'rolls back the edit and does not enqueue when the audit entry fails' do
      announcement = Fabricate(:announcement, text: 'Original')
      manager = Announcements::Manage.new(announcement, actor_id: Fabricate(:admin_user).account_id)
      allow(Admin::ActionLog).to receive(:create!).and_raise('audit unavailable')
      expect(PublishScheduledAnnouncementWorker).not_to receive(:perform_async)

      expect { ApplicationRecord.transaction(requires_new: true) { manager.edit(text: 'Correction') } }.to raise_error('audit unavailable')
      expect(announcement.reload.text).to eq('Original')
    end
  end

  describe 'standalone announcement lifecycle', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'commits scoped mutations and their jobs through the deployed grants', :aggregate_failures do
      admin = Fabricate(:admin_user)
      viewer = Fabricate(:account)
      other = Fabricate(:account)
      announcement = described_class.new(text: 'Server news', scheduled_at: 1.day.from_now)
      manager = Announcements::Manage.new(announcement, actor_id: admin.account_id)

      with_standalone_writer do |source|
        expect(manager.create).to be(true)
        expect(announcement).not_to be_published
        expect(manager.edit(text: 'Planned server news')).to be(true)
        expect(manager.publish!).to be(true)
        expect(announcement).to be_published

        mute = AnnouncementMutes.dismiss!(account_id: viewer.id, announcement_id: announcement.id)
        expect(AnnouncementMutes.dismiss!(account_id: viewer.id, announcement_id: announcement.id)).to eq(mute)
        expect(AnnouncementMutes.muted?(account_id: other.id, announcement_id: announcement.id)).to be(false)

        source.transaction(connection_owner: ApplicationRecord) do
          AnnouncementReactions.create!(account_id: viewer.id, announcement_id: announcement.id, name: '❤️')
          raise Mastodon::Persistence::Rollback
        end
        expect(announcement.reactions).to be_empty
        expect(PublishAnnouncementReactionWorker.jobs).to be_empty

        reaction_id = AnnouncementReactions.create!(account_id: viewer.id, announcement_id: announcement.id, name: '👍')
        expect { AnnouncementReactions.find_id!(account_id: other.id, announcement_id: announcement.id, name: '👍') }
          .to raise_error(Mastodon::Persistence::RecordNotFound)
        expect(Announcements::Page.load(viewer.id).reactions.fetch(announcement.id).sole).to have_attributes(name: '👍', count: 1, me: true)
        AnnouncementReactions.destroy!(id: reaction_id, announcement_id: announcement.id, name: '👍')

        Announcements::Distribution.enqueue!(announcement.id)
        expect { Announcements::Distribution.enqueue!(announcement.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
        expect(manager.unpublish!).to be(true)
        expect(manager.destroy!).to be(true)
      end

      expect(Announcement.exists?(announcement.id)).to be(false)
      expect(AnnouncementMutes.muted?(account_id: viewer.id, announcement_id: announcement.id)).to be(false)
      expect(PublishAnnouncementReactionWorker.jobs.pluck('args')).to eq([[announcement.id, '👍'], [announcement.id, '👍']])
      expect(PublishScheduledAnnouncementWorker).to have_enqueued_sidekiq_job(announcement.id).once
      expect(UnpublishAnnouncementWorker).to have_enqueued_sidekiq_job(announcement.id).once
      expect(Admin::DistributeAnnouncementNotificationWorker).to have_enqueued_sidekiq_job(announcement.id).once
    end
  end

end
