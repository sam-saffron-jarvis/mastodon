# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Boost creation persistence', :clean_committed_records, use_transactional_tests: false do
  subject(:boost) { Status.new(account:, reblog: target, text: '', visibility: :public) }

  let(:account) { Fabricate(:account) }
  let(:target) { Fabricate(:status) }

  it 'uses the database Snowflake ID and persists the boost’s conversation and counters', :aggregate_failures do
    boost
    ApplicationRecord.transaction do
      transaction_ms = ApplicationRecord.lease_connection.select_value("SELECT (date_part('epoch', now()) * 1000)::bigint")
      boost.save!

      expect(boost.id >> 16).to eq(transaction_ms)
      expect(boost.reload).to have_attributes(account_id: account.id, reblog_of_id: target.id, text: '', visibility: 'public', uri: nil)
      expect(boost.conversation).to have_attributes(parent_status_id: boost.id, parent_account_id: account.id)
      expect(target.reload.reblogs_count).to eq(0)
    end
    expect(boost.reload.uri).to be_present
    expect(target.reload.reblogs_count).to eq(1)
  end

  it 'keeps explicit Snowflake IDs and the same guarded relationship' do
    explicit_id = Mastodon::Snowflake.id_at(1.day.ago)
    boost.id = explicit_id
    boost.save!

    expect(boost.reload).to have_attributes(id: explicit_id, reblog_of_id: target.id)
  end

  it 'normalizes an ID-only boost of a boost without loading the wrapper', :aggregate_failures do
    wrapper = Status.new(account: Fabricate(:account), reblog: target, visibility: :public).tap(&:save!)
    draft = Status.new(account:, reblog_of_id: wrapper.id, visibility: :public)
    allow(StatusGraphQueries::FindStatus).to receive(:call).and_call_original
    expect(StatusGraphQueries::FindStatus).not_to receive(:call).with(anything, id: wrapper.id)

    expect { draft.save! }.to change { target.reload.reblogs_count }.by(1)

    expect(draft.reblog_of_id).to eq(target.id)
  end

  it 'rejects an independently built duplicate boost rather than hiding the validation error', :aggregate_failures do
    existing = ReblogService.new.call(account, target)

    expect { boost.save! }.to raise_error(Mastodon::Persistence::RecordInvalid) do |error|
      expect(error.record.errors.details).to include(reblog: [{ error: :taken }])
    end
    expect(target.reblogs.map(&:id)).to eq([existing.id])
    expect(target.reload.reblogs_count).to eq(1)
  end

  %i(discarded deleted).each do |target_state|
    it "rolls back the draft and never retries when the original becomes #{target_state} at the insert boundary", :aggregate_failures do
      original_id = target.id
      boost
      guard = Reblogs::Queries::LockKeptTarget
      expect(guard).to receive(:call).with(anything, id: original_id).once.and_wrap_original do |lock, db, **binds|
        on_separate_database_connection(ApplicationRecord) do
          original = Status.find(original_id)
          target_state == :discarded ? original.discard! : original.destroy!
        end
        lock.call(db, **binds)
      end
      conversations = Conversation.count

      expect { boost.save! }.to raise_error(Mastodon::Persistence::InvalidForeignKey, /reblog_of_id/)
      expect(Conversation.count).to eq(conversations) if target_state == :discarded
      expect(Status.find_by(id: original_id)).to be_nil
      expect(target.reblogs).to be_empty
    end
  end
end
