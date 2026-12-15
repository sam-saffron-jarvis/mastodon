# frozen_string_literal: true

require 'rails_helper'

RSpec.describe FeaturedTags do
  let(:account) { Fabricate(:account) }

  describe '.create!' do
    it 'normalizes the name' do
      featured_tag = described_class.create!(account, '  #hashtag  ')

      expect(featured_tag.name).to eq('hashtag')
      expect(featured_tag.account).to eq(account)
      expect(featured_tag.tag.name).to eq('hashtag')
    end

    context 'with no matching tag' do
      it 'creates a new tag' do
        expect { described_class.create!(account, 'tag') }
          .to change(Tag, :count).by(1)
      end
    end

    context 'with a matching tag' do
      it 'reuses the tag' do
        tag = Fabricate(:tag, name: 'tag')

        expect { described_class.create!(account, 'tag') }
          .to_not change(Tag, :count)

        expect(described_class.for_account(account).last.tag).to eq(tag)
      end
    end

    context 'when the account already has the tag featured' do
      before { described_class.create!(account, 'Test') }

      it 'rejects the duplicate on tag_id' do
        expect { described_class.create!(account, 'Test') }
          .to raise_error(ActiveRecord::RecordInvalid, /Tag has already been taken/)
      end
    end

    context 'when the account has hit the limit' do
      before { stub_const 'FeaturedTag::LIMIT', 1 }

      context 'with a local account' do
        let(:account) { Fabricate(:account, domain: nil) }

        before { described_class.create!(account, 'first') }

        it 'rejects the extra tag' do
          expect { described_class.create!(account, 'second') }
            .to raise_error(ActiveRecord::RecordInvalid, /#{I18n.t('featured_tags.errors.limit')}/)
        end
      end

      context 'with a remote account' do
        let(:account) { Fabricate(:account, domain: 'host.example') }

        before { described_class.create!(account, 'first') }

        it 'does not apply the local limit' do
          expect { described_class.create!(account, 'second') }
            .to_not raise_error
        end
      end
    end

    context 'with an invalid name' do
      it 'rejects it without persisting a tag created during validation' do
        expect { described_class.create!(account, 'asj&*!') }
          .to raise_error(ActiveRecord::RecordInvalid, /Name is invalid/)
        expect(Tag.find_normalized('asj')).to be_nil
      end
    end

    context 'with a blank name and no tag' do
      it 'rejects it' do
        expect { described_class.create!(account, nil) }
          .to raise_error(ActiveRecord::RecordInvalid, /Name can't be blank/)
      end
    end

    describe 'stats' do
      it 'sets values to nil when no statuses are relevant' do
        featured_tag = described_class.create!(account, 'nothing')

        expect(featured_tag.statuses_count).to eq(0)
        expect(featured_tag.last_status_at).to be_nil
      end

      it 'recounts relevant statuses' do
        tag = Fabricate(:tag, name: 'test')
        status = Fabricate(:status, visibility: :public, created_at: 10.days.ago)
        status.add_tag(tag)

        featured_tag = described_class.create!(status.account, 'test')

        expect(featured_tag.statuses_count).to eq(1)
        expect(featured_tag.last_status_at).to be_within(0.1).of(status.created_at)
      end
    end
  end

  describe '.find_or_create!' do
    it 'returns the existing tag and does not create a second row' do
      existing = described_class.create!(account, 'Test')

      record, created = described_class.find_or_create!(account, 'Test')

      expect(record).to eq(existing)
      expect(created).to be(false)
      expect(described_class.for_account(account).size).to eq(1)
    end

    it 'creates and reports the creation once' do
      record, created = described_class.find_or_create!(account, 'new')

      expect(created).to be(true)
      expect(record.name).to eq('new')
    end
  end

  describe '.increment_for' do
    it 'increases the count and updates the last_status_at timestamp' do
      featured_tag = described_class.create!(account, 'test')
      timestamp = 5.days.ago

      described_class.increment_for(account, [featured_tag.tag_id], timestamp)

      updated = described_class.find(featured_tag.id)
      expect(updated.statuses_count).to eq(1)
      expect(updated.last_status_at).to be_within(0.1).of(timestamp)
    end

    it 'ignores other accounts and tags' do
      featured_tag = described_class.create!(account, 'test')
      other = described_class.create!(Fabricate(:account), 'test')

      described_class.increment_for(account, [other.tag_id + 1], Time.current)

      expect(described_class.find(featured_tag.id).statuses_count).to eq(0)
    end
  end

  describe '.decrement' do
    let(:tag) { Tag.find_normalized!('test') }
    let(:account) { Fabricate(:account) }

    before { described_class.create!(account, 'test') }

    def featured_tag
      described_class.for_account(account).first
    end

    context 'when removing the last status using the tag' do
      let(:status) { Fabricate(:status, visibility: :public, account: account, created_at: 10.days.ago) }

      before do
        status.add_tag(tag)
        described_class.increment_for(account, [tag.id], status.created_at)
      end

      it 'decreases the count and clears the timestamp' do
        updated = described_class.decrement(featured_tag, status)

        expect(updated.statuses_count).to eq(0)
        expect(updated.last_status_at).to be_nil
      end
    end

    context 'when removing a previous status using the tag' do
      let(:previous_status) { Fabricate(:status, visibility: :public, account: account, created_at: 1.month.ago) }
      let(:status) { Fabricate(:status, visibility: :public, account: account, created_at: 10.days.ago) }

      before do
        previous_status.add_tag(tag)
        status.add_tag(tag)
        described_class.increment_for(account, [tag.id], previous_status.created_at)
        described_class.increment_for(account, [tag.id], status.created_at)
      end

      it 'decreases the count but keeps the timestamp' do
        before_timestamp = featured_tag.last_status_at
        updated = described_class.decrement(featured_tag, previous_status)

        expect(updated.statuses_count).to eq(1)
        expect(updated.last_status_at).to be_within(0.1).of(before_timestamp)
      end
    end

    context 'when removing the most recent use of the tag' do
      let(:previous_status) { Fabricate(:status, visibility: :public, account: account, created_at: 1.month.ago) }
      let(:status) { Fabricate(:status, visibility: :public, account: account, created_at: 10.days.ago) }

      before do
        previous_status.add_tag(tag)
        status.add_tag(tag)
        described_class.increment_for(account, [tag.id], previous_status.created_at)
        described_class.increment_for(account, [tag.id], status.created_at)
      end

      it 'decreases the count and moves the timestamp back' do
        updated = described_class.decrement(featured_tag, status)

        expect(updated.statuses_count).to eq(1)
        expect(updated.last_status_at).to be_within(0.1).of(previous_status.created_at)
      end
    end
  end

  describe '.destroy!' do
    it 'deletes the row' do
      featured_tag = described_class.create!(account, 'test')

      described_class.destroy!(featured_tag)

      expect(described_class.for_account(account)).to be_empty
    end
  end

  describe 'tag-name deletes' do
    let!(:first) { described_class.create!(account, 'first') }
    let!(:second) { described_class.create!(account, 'second') }

    it 'deletes only the named tags' do
      described_class.destroy_for_tag_names(account, ['first'])

      expect(described_class.for_account(account).map(&:name)).to contain_exactly('second')
    end

    it 'deletes everything except the named tags' do
      described_class.destroy_excluding_tag_names(account, ['first'])

      expect(described_class.for_account(account).map(&:name)).to contain_exactly('first')
    end

    it 'deletes nothing for an empty set, like the stock IN (NULL)' do
      expect(described_class.destroy_for_tag_names(account, [])).to eq(0)
      expect(described_class.destroy_excluding_tag_names(account, [])).to eq(0)
      expect(described_class.for_account(account).map(&:id)).to contain_exactly(first.id, second.id)
    end
  end

  describe 'relationship helpers' do
    it 'exposes tag ids and existence for the presenter and serializer' do
      featured_tag = described_class.create!(account, 'test')

      expect(described_class.exists?(account_id: account.id, tag_id: featured_tag.tag_id)).to be(true)
      expect(described_class.tag_ids_for(account)).to eq([featured_tag.tag_id])
      expect(described_class.tag_ids_for_tags(account_id: account.id, tag_ids: [featured_tag.tag_id])).to eq([featured_tag.tag_id])
      expect(described_class.names_for(account)).to eq(['test'])
    end
  end
end
