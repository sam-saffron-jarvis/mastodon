# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AnnouncementReactions do
  let(:announcement) { Fabricate(:announcement) }
  let(:account) { Fabricate(:account) }

  def reaction_rows
    ActiveRecord::Base.connection.select_all(
      'SELECT account_id, announcement_id, name, custom_emoji_id, created_at, updated_at FROM announcement_reactions ORDER BY id'
    ).to_a
  end

  describe '.create!' do
    it 'commits one row with Rails precision timestamps and returns its id', :aggregate_failures do
      id = described_class.create!(account_id: account.id, announcement_id: announcement.id, name: '😀')

      expect(reaction_rows.size).to eq(1)
      expect(reaction_rows.first).to include(
        'account_id' => account.id,
        'announcement_id' => announcement.id,
        'name' => '😀',
        'custom_emoji_id' => nil
      )
      expect(reaction_rows.first['created_at']).to eq(reaction_rows.first['updated_at'])
      expect(id).to eq(ActiveRecord::Base.connection.select_value('SELECT id FROM announcement_reactions'))
    end

    it 'resolves a local enabled custom emoji by shortcode' do
      custom_emoji = Fabricate(:custom_emoji)

      described_class.create!(account_id: account.id, announcement_id: announcement.id, name: custom_emoji.shortcode)

      expect(reaction_rows.first['custom_emoji_id']).to eq(custom_emoji.id)
    end

    it 'rejects a disabled custom emoji shortcode as an unknown emoji' do
      custom_emoji = Fabricate(:custom_emoji, disabled: true)

      expect { described_class.create!(account_id: account.id, announcement_id: announcement.id, name: custom_emoji.shortcode) }
        .to raise_error(ActiveRecord::RecordInvalid, "Validation failed: Name #{I18n.t('reactions.errors.unrecognized_emoji')}")
      expect(reaction_rows).to be_empty
    end

    it 'enqueues the publish intent after the commit' do
      described_class.create!(account_id: account.id, announcement_id: announcement.id, name: '😀')

      expect(PublishAnnouncementReactionWorker.jobs.size).to eq(1)
      expect(PublishAnnouncementReactionWorker.jobs.last['args']).to eq([announcement.id, '😀'])
    end

    it 'does not enqueue the publish intent when the surrounding transaction rolls back' do
      expect do
        ActiveRecord::Base.transaction do
          described_class.create!(account_id: account.id, announcement_id: announcement.id, name: '😀')
          raise ActiveRecord::Rollback
        end
      end.to(not_change { PublishAnnouncementReactionWorker.jobs.size })
    end

    it 'raises the stock duplicate error for an existing reaction' do
      Fabricate(:announcement_reaction, account: account, announcement: announcement, name: '😀')

      expect { described_class.create!(account_id: account.id, announcement_id: announcement.id, name: '😀') }
        .to raise_error(ActiveRecord::RecordNotUnique)
      expect(reaction_rows.size).to eq(1)
    end

    it 'raises the stock validation error for an unsupported name' do
      expect { described_class.create!(account_id: account.id, announcement_id: announcement.id, name: 'INVALID') }
        .to raise_error(ActiveRecord::RecordInvalid, "Validation failed: Name #{I18n.t('reactions.errors.unrecognized_emoji')}")
      expect(reaction_rows).to be_empty
    end

    it 'raises the stock reaction cap error once the limit is reached' do
      stub_const 'ReactionValidator::LIMIT', 1
      Fabricate(:announcement_reaction, announcement: announcement, name: '❤️')

      expect { described_class.create!(account_id: account.id, announcement_id: announcement.id, name: '😀') }
        .to raise_error(ActiveRecord::RecordInvalid, "Validation failed: #{I18n.t('reactions.errors.limit_reached')}")
    end

    it 'allows a name the announcement already has once the limit is reached' do
      stub_const 'ReactionValidator::LIMIT', 1
      existing = Fabricate(:announcement_reaction, announcement: announcement, name: '❤️')

      expect { described_class.create!(account_id: account.id, announcement_id: announcement.id, name: existing.name) }
        .to_not raise_error
    end
  end

  describe '.find_id!' do
    it 'retains the scoped not-found diagnostic and metadata' do
      expect { described_class.find_id!(account_id: account.id, announcement_id: announcement.id, name: '😀') }
        .to raise_error(ActiveRecord::RecordNotFound, /Couldn't find AnnouncementReaction with \[WHERE/) { |error|
          expect([error.model, error.primary_key, error.id]).to eq(['AnnouncementReaction', 'id', nil])
        }
    end
  end

  describe '.destroy!' do
    it 'deletes only the viewer row and enqueues the publish intent', :aggregate_failures do
      reaction = Fabricate(:announcement_reaction, account: account, announcement: announcement, name: '😀')
      other = Fabricate(:announcement_reaction, announcement: announcement, name: '😀')
      id = described_class.find_id!(account_id: account.id, announcement_id: announcement.id, name: '😀')

      described_class.destroy!(id:, announcement_id: announcement.id, name: '😀')

      expect(id).to eq(reaction.id)
      expect(reaction_rows.pluck('account_id')).to contain_exactly(other.account_id)
      expect(PublishAnnouncementReactionWorker.jobs.last['args']).to eq([announcement.id, '😀'])
    end

    it 'does not enqueue when another delete wins after the scoped lookup' do
      reaction = Fabricate(:announcement_reaction, account: account, announcement: announcement, name: '😀')
      id = described_class.find_id!(account_id: account.id, announcement_id: announcement.id, name: '😀')
      reaction.destroy!

      expect { described_class.destroy!(id:, announcement_id: announcement.id, name: '😀') }
        .to not_change(PublishAnnouncementReactionWorker.jobs, :size)
    end
  end

  describe '.counts' do
    it 'groups by name and custom emoji, ordered by the first reaction', :aggregate_failures do
      later = Fabricate(:custom_emoji)
      earlier = Fabricate(:custom_emoji)
      Fabricate(:announcement_reaction, announcement: announcement, name: later.shortcode, created_at: 1.hour.ago)
      Fabricate(:announcement_reaction, announcement: announcement, name: earlier.shortcode, created_at: 2.hours.ago)
      Fabricate(:announcement_reaction, announcement: announcement, name: later.shortcode)

      reactions = announcement.reactions

      expect(reactions.map(&:name)).to eq([earlier.shortcode, later.shortcode])
      expect(reactions.map(&:count)).to eq([1, 2])
      expect(reactions.map(&:me)).to eq([false, false])
      expect(reactions.last.custom_emoji).to eq(later)
    end

    it 'sets me for the viewer without changing another viewer answer' do
      Fabricate(:announcement_reaction, announcement: announcement, name: '😀')
      Fabricate(:announcement_reaction, announcement: announcement, account: account, name: '❤️')

      expect(announcement.reactions(account).map { |reaction| [reaction.name, reaction.me] })
        .to eq([['😀', false], ['❤️', true]])
      expect(announcement.reactions(Fabricate(:account)).map(&:me)).to eq([false, false])
    end

    it 'returns an empty list when reactions are disabled' do
      allow(Rails.configuration.x.mastodon).to receive(:disable_announcement_reactions).and_return(true)
      Fabricate(:announcement_reaction, announcement: announcement, name: '😀')

      expect(announcement.reactions).to eq([])
    end
  end

  describe '.delete_for_announcement' do
    it 'deletes the rows for one announcement only', :aggregate_failures do
      Fabricate(:announcement_reaction, account: account, announcement: announcement)
      other = Fabricate(:announcement_reaction, account: account)

      expect(described_class.delete_for_announcement(announcement.id)).to eq(1)
      expect(reaction_rows.pluck('announcement_id')).to eq([other.announcement_id])
    end
  end

  describe 'the reaction record' do
    subject { Fabricate.build :announcement_reaction }

    it 'validates the name and the reaction rules' do
      subject.name = ''
      expect(subject).to_not be_valid
      expect(subject.errors[:name]).to contain_exactly("can't be blank")

      subject.name = '😀'
      expect(subject).to be_valid

      subject.name = 'INVALID'
      expect(subject).to_not be_valid
      expect(subject.errors[:name]).to contain_exactly(I18n.t('reactions.errors.unrecognized_emoji'))
    end

    describe 'setting the custom emoji association' do
      subject { Fabricate.build :announcement_reaction, name: }

      context 'when name is missing' do
        let(:name) { '' }

        it 'does not set the association' do
          expect { subject.valid? }
            .to not_change(subject, :custom_emoji).from(be_blank)
        end
      end

      context 'when name matches a custom emoji shortcode' do
        let(:name) { 'custom' }
        let!(:custom_emoji) { Fabricate :custom_emoji, shortcode: 'custom' }

        it 'sets the association and its id' do
          expect { subject.valid? }
            .to change(subject, :custom_emoji).from(be_blank).to(custom_emoji)
          expect(subject.custom_emoji_id).to eq(custom_emoji.id)
        end
      end

      context 'when name does not match a custom emoji' do
        let(:name) { 'custom' }

        it 'does not set the association' do
          expect { subject.valid? }
            .to not_change(subject, :custom_emoji).from(be_blank)
        end
      end
    end
  end

  describe 'retirement' do
    it 'removes the class and the announcement association', :aggregate_failures do
      expect(defined?(AnnouncementReaction)).to be_nil
      expect(Announcement.new).to_not respond_to(:announcement_reactions)
      expect(described_class::Reaction.new).to be_a(ActiveModel::Model)
      expect(described_class::Reaction.new).to_not be_a(ActiveRecord::Base)
    end
  end
end
