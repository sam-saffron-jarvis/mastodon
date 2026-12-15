# frozen_string_literal: true

require 'rails_helper'

RSpec.describe InstanceModerationNote do
  describe '.for_domain' do
    it 'returns the instance notes sorted by oldest first' do
      instance = Instance.find_or_initialize_by(domain: 'mastodon.example')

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
