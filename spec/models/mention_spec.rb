# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Mention do
  describe 'persistence' do
    let(:author) { Fabricate(:account) }
    let(:recipient) { Fabricate(:account) }
    let(:status) { Fabricate(:status, account: author) }

    it 'requires a real recipient and status', :aggregate_failures do
      mention = described_class.new(account_id: -1, status_id: -1)

      expect { mention.save! }.to raise_error(Mastodon::Persistence::RecordInvalid)
      expect(mention.errors.of_kind?(:account, :blank)).to be(true)
      expect(mention.errors.of_kind?(:status, :blank)).to be(true)
      expect(mention).not_to be_persisted
    end

    it 'rejects a repeated recipient on the same status even when the existing mention is silent', :aggregate_failures do
      existing = described_class.create!(account: recipient, status: status, silent: true)
      duplicate = described_class.create(account: recipient, status: status)
      other_status = Fabricate(:status, account: author)
      another = described_class.create!(account: recipient, status: other_status)
      other_recipient = described_class.create!(account: Fabricate(:account), status: status)

      expect(duplicate.errors.of_kind?(:account_id, :taken)).to be(true)
      expect(duplicate).not_to be_persisted
      expect(described_class.for_status(status.id)).to contain_exactly(existing, other_recipient)
      expect(another.reload).to have_attributes(account: recipient, status: other_status)
    end

    it 'resets the dirty snapshot when reloading a persisted mention', :aggregate_failures do
      mention = described_class.create!(account: recipient, status: status)
      mention.silent = true

      expect(mention.changes).to eq('silent' => [false, true])
      expect(mention.reload).not_to be_changed
      expect(mention).not_to be_silent
    end

    it 'reuses its row when switching a mention between silent and active', :aggregate_failures do
      mention = described_class.create!(account: recipient, status: status)
      expect(status.active_mentions).to contain_exactly(mention)

      mention.update!(silent: true)
      expect(status.active_mentions).to be_empty
      expect(mention.reload).to be_silent

      # Use the parent's loaded mention to exercise its active-mention cache.
      mention = status.mentions.sole
      mention.update!(silent: false)
      expect(status.active_mentions).to contain_exactly(mention)
      expect(described_class.for_status(status.id)).to contain_exactly(mention)
    end
  end

  describe 'standalone writes', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'removes only the mention notification in the same transaction as the mention', :aggregate_failures do
      status = Fabricate(:status)
      account = Fabricate(:account)
      mention = with_standalone_writer do
        described_class.create!(status: status, account: account, silent: true).tap { |row| row.update!(silent: false) }
      end
      notification = Fabricate(:notification, activity: mention, account: account, from_account: status.account)
      other = Fabricate(:notification, activity: status, account: account, from_account: status.account)

      with_standalone_writer do |source|
        source.transaction do
          mention.destroy
          expect(Notification.find_by(id: notification.id)).to be_nil
          expect(described_class.find_by(id: mention.id)).to be_nil
          raise Mastodon::Persistence::Rollback
        end

        expect(mention).to be_persisted
        expect(described_class.find_by(id: mention.id)).to eq(mention)
        expect(Notification.find_by(id: notification.id)).to eq(notification)
        mention.destroy
      end

      expect(described_class.find_by(id: mention.id)).to be_nil
      expect(Notification.find_by(id: notification.id)).to be_nil
      expect(Notification.find_by(id: other.id)).to eq(other)
    end
  end
end
