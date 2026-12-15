# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CollectionItem do
  describe 'Validations' do
    subject { Fabricate.build(:collection_item) }

    it 'persists and reloads each named state' do
      collection = Fabricate(:collection)
      %i(pending accepted rejected revoked).each do |state|
        item = Fabricate(:collection_item, collection:, state:)
        expect(item.reload.state).to eq(state.to_s)
      end
    end

    it 'rejects unknown states and a position that is not a positive integer', :aggregate_failures do
      subject.state = :unknown
      expect(subject).not_to be_valid
      expect(subject.errors[:state]).not_to be_empty

      subject.state = :pending
      [0, -1, '1garbage', '1.5', 'abc'].each do |value|
        subject.position = value
        expect(subject).not_to be_valid
        expect(subject.errors[:position]).not_to be_empty
      end
    end

    context 'when account inclusion is accepted' do
      subject { Fabricate.build(:collection_item, state: :accepted) }

      it { is_expected.to validate_presence_of(:account) }
    end

    context 'when item is not local' do
      subject { Fabricate.build(:collection_item, collection: remote_collection, account:) }

      let(:account) { Fabricate.build(:remote_account) }
      let(:remote_collection) { Fabricate.build(:collection, local: false) }

      it { is_expected.to validate_presence_of(:uri) }

      context 'when account is not present' do
        subject { Fabricate.build(:collection_item, collection: remote_collection, account: nil) }

        it { is_expected.to validate_presence_of(:approval_uri) }
      end

      context 'when account is local' do
        let(:account) { Fabricate.build(:account) }

        it { is_expected.to_not validate_presence_of(:uri) }
      end
    end

    context 'when account is not present' do
      subject { Fabricate.build(:unverified_remote_collection_item) }

      it { is_expected.to validate_presence_of(:object_uri) }

      context 'when another item without account exists' do
        subject { Fabricate.build(:unverified_remote_collection_item, collection:) }

        let(:collection) { Fabricate(:remote_collection) }

        before do
          Fabricate(:unverified_remote_collection_item, collection:)
          collection.reload
        end

        it { is_expected.to be_valid }
      end
    end
  end

  describe 'Creation' do
    let(:collection) { Fabricate(:collection) }
    let(:other_collection) { Fabricate(:collection) }
    let(:account) { Fabricate(:account) }
    let(:other_account) { Fabricate(:account) }

    it 'automatically sets the `position` if absent' do
      first_item = collection.collection_items.create(account:)
      second_item = collection.collection_items.create(account: other_account)
      unrelated_item = other_collection.collection_items.create(account:)
      custom_item = other_collection.collection_items.create(account: other_account, position: 7)

      expect(first_item.position).to eq 1
      expect(second_item.position).to eq 2
      expect(unrelated_item.position).to eq 1
      expect(custom_item.position).to eq 7
    end

    it 'automatically sets the position if explicitly set to `nil`' do
      item = collection.collection_items.create!(account:, position: nil)

      expect(item.position).to eq 1
    end

    it 'keeps an explicit first position when other members already exist' do
      collection.collection_items.create!(account:, position: 5)
      item = collection.collection_items.create!(account: other_account, position: 1)

      expect(item.reload.position).to eq(1)
      expect(collection.reload.item_count).to eq(2)
      expect(collection.collection_items.map(&:id).first).to eq(item.id)
    end

    it 'does not persist unsaved associations or increment counts for an invalid position', :aggregate_failures do
      item = Fabricate.build(:collection_item, position: '1garbage')

      expect { expect(item.save).to be(false) }.not_to change(Collection, :count)
      expect(item.account).to be_new_record
      expect(item.collection).to be_new_record
    end

    it 'automatically sets `activity_uri` when account is remote' do
      item = collection.collection_items.create(account: Fabricate(:remote_account))

      expect(item.activity_uri).to be_present
    end
  end
end
