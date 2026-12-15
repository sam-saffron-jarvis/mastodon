# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Vacuum::StatusesVacuum do
  subject { described_class.new(retention_period) }

  let(:retention_period) { 7.days }

  let(:remote_account) { Fabricate(:account, domain: 'example.com') }

  describe '#perform' do
    let!(:remote_status_old) { Fabricate(:status, account: remote_account, created_at: (retention_period + 2.days).ago) }
    let!(:remote_status_recent) { Fabricate(:status, account: remote_account, created_at: (retention_period - 2.days).ago) }
    let!(:local_status_old) { Fabricate(:status, created_at: (retention_period + 2.days).ago) }
    let!(:local_status_recent) { Fabricate(:status, created_at: (retention_period - 2.days).ago) }

    it 'deletes remote statuses past the retention period and keeps others' do
      subject.perform

      expect { remote_status_old.reload }
        .to raise_error ActiveRecord::RecordNotFound

      expect { local_status_old.reload }
        .to_not raise_error

      expect { remote_status_recent.reload }
        .to_not raise_error

      expect { local_status_recent.reload }
        .to_not raise_error
    end
  end

  context 'with a direct message in two inboxes', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'locks the matching inboxes, removes the remote message and retains local history' do
      author = Fabricate(:account)
      first = Fabricate(:status, account: author, visibility: :direct, created_at: 12.days.ago)
      reply = Fabricate(:status, account: remote_account, visibility: :direct, thread: first, created_at: 10.days.ago)
      thread_id = reply.conversation_id
      inbox = AccountConversation.create!(account: author, conversation_id: thread_id,
                                          participant_account_ids: [remote_account.id], status_ids: [first.id, reply.id])
      only_reply = AccountConversation.create!(account: Fabricate(:account), conversation_id: thread_id,
                                               participant_account_ids: [remote_account.id], status_ids: [reply.id])

      with_standalone_writer { subject.perform }

      expect { reply.reload }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect { only_reply.reload }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(inbox.reload.status_ids).to eq([first.id])
      expect(inbox.last_status_id).to eq(first.id)
      expect(first.reload).to be_persisted
    end
  end
end
