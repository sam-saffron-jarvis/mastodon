# frozen_string_literal: true

require 'rails_helper'

RSpec.describe InstanceModerationNote do
  describe '.for_domain' do
    it 'loads each note with its own author' do
      first = Fabricate(:instance_moderation_note, domain: 'mastodon.example')
      second = Fabricate(:instance_moderation_note, domain: first.domain)
      notes = described_class.for_domain(first.domain)
      authors = [first.account, second.account]

      expect(statement_dispatches { expect(notes.map(&:account)).to eq(authors) }).to eq(0)
    end

    it 'returns the instance notes sorted by oldest first' do
      instance = Instance.for_moderation('mastodon.example')

      note1 = Fabricate(:instance_moderation_note, domain: instance.domain)
      note2 = Fabricate(:instance_moderation_note, domain: instance.domain)

      Fabricate(:instance_moderation_note, domain: 'other.example')

      expect(described_class.for_domain(instance.domain)).to eq [note1, note2]
    end
  end

  describe 'Validations' do
    subject { Fabricate.build :instance_moderation_note }

    it { is_expected.to allow_value('non-existent.example').for(:domain) }
    it { is_expected.to validate_length_of(:content).is_at_most(described_class::CONTENT_SIZE_LIMIT) }
    it { is_expected.to validate_presence_of(:content, :domain) }
  end
end

RSpec.describe InstanceModerationNote do
  describe '.find' do
    it 'raises without a statement for a nil id' do
      expect { described_class.find(nil) }
        .to raise_error(ActiveRecord::RecordNotFound, "Couldn't find InstanceModerationNote without an ID")
    end

    it 'raises without a statement for an out-of-range id' do
      expect { described_class.find('999999999999999999999') }
        .to raise_error(ActiveRecord::RecordNotFound, %(Couldn't find InstanceModerationNote with 'id'="999999999999999999999"))
    end

    it 'returns an empty array for an empty array' do
      expect(described_class.find([])).to eq []
    end
  end

  describe 'associations' do
    it 'autosaves a new associated account before the note' do
      note = described_class.new(content: 'autosaved', domain: 'autosave.example')

      note.account = Account.new(username: 'autosaved_account')
      note.save!

      expect(note.account).to be_persisted
      expect(note.account_id).to eq note.account.id
    end

    it 'destroys the notes of an account with the account' do
      account = Fabricate(:account)
      note = Fabricate(:instance_moderation_note, account: account)

      account.destroy!

      expect { described_class.find(note.id) }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end
end

RSpec.describe InstanceModerationNote, :clean_committed_records, use_transactional_tests: false do
  include_context 'with the standalone writer'

  it 'materializes a new domain only after its note commits', :aggregate_failures do
    author = Fabricate(:account)
    rolled_back = described_class.new(account: author, content: 'Rollback', domain: 'rollback.example')
    committed = described_class.new(account: author, content: 'Commit', domain: 'commit.example')
    allow(described_class).to receive(:materialize)

    with_standalone_writer do |source|
      source.transaction do
        rolled_back.save!
        expect(described_class).not_to have_received(:materialize)
        raise Mastodon::Persistence::Rollback
      end
      expect(described_class.for_domain(rolled_back.domain)).to be_empty
      expect(described_class).not_to have_received(:materialize)

      source.transaction do
        committed.save!
        expect(described_class).not_to have_received(:materialize)
      end
      expect(described_class.for_domain(committed.domain)).to eq([committed])
      expect(described_class).to have_received(:materialize).with(committed.domain).once
    end
  end

  it 'removes only the selected author’s notes in one standalone statement', :aggregate_failures do
    author = Fabricate(:account)
    domain = 'shared.example'
    Fabricate.times(2, :instance_moderation_note, account: author, domain: domain)
    foreign = Fabricate(:instance_moderation_note, domain: domain)

    with_standalone_writer do
      expect(statement_dispatches { described_class.delete_for_account(author.id) }).to eq(1)
      expect(described_class.for_domain(domain)).to eq([foreign])
    end
  end
end
