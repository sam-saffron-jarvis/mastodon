# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CustomEmojiCategory do
  def build_emoji(shortcode, attributes = {})
    emoji = Fabricate.build(:custom_emoji, shortcode: shortcode, **attributes)
    emoji.save!
    emoji
  end

  it 'is not an ActiveRecord model' do
    expect(described_class.ancestors).to_not include(ApplicationRecord)
    expect(described_class.superclass).to eq(Object)
    expect(described_class).to_not respond_to(:reflect_on_all_associations)
    expect(CustomEmoji).to_not respond_to(:reflect_on_association)
  end

  describe 'validations' do
    it 'requires a name' do
      category = described_class.new(name: nil)

      expect(category).to_not be_valid
      expect(category.errors.full_messages).to eq(["Name can't be blank"])
    end

    it 'rejects a duplicate name with the stock error' do
      described_class.create!(name: 'Duplicate')
      duplicate = described_class.new(name: 'Duplicate')

      expect(duplicate).to_not be_valid
      expect(duplicate.errors.full_messages).to eq(['Name has already been taken'])
      expect { duplicate.save! }.to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Name has already been taken')
    end

    it 'does not repeat the uniqueness check for an unchanged persisted name' do
      category = described_class.create!(name: 'Unchanged')
      queries = 0
      listener = ->(*) { queries += 1 }

      ActiveSupport::Notifications.subscribed(listener, 'sql.active_record') { category.valid? }

      expect(queries).to eq(0)
    end
  end

  describe 'persistence' do
    it 'inserts, updates, reloads and destroys through explicit statements' do
      category = described_class.new(name: 'Admin category')

      expect { category.save! }
        .to change(described_class, :count).by(1)
      expect(category).to be_persisted
      expect(category.id).to be_present
      expect(category.created_at).to eq(category.updated_at)

      travel_to(1.hour.from_now) do
        category.update!(name: 'Renamed category')

        expect(category.reload.name).to eq('Renamed category')
        expect(category.updated_at).to be > category.created_at
      end

      expect { category.destroy! }
        .to change(described_class, :count).by(-1)
      expect(category).to_not be_persisted
      expect(category).to be_destroyed
      expect { category.reload }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it 'does not touch updated_at for a no-op update' do
      category = described_class.create!(name: 'No-op').reload
      original_updated_at = category.updated_at

      travel_to(1.hour.from_now) do
        category.update!(name: 'No-op')

        expect(category.reload.updated_at).to eq(original_updated_at)
      end
    end

    it 'preserves independent edits committed after an independent load' do
      category = described_class.create!(name: 'original name')
      first = described_class.find(category.id)
      second = described_class.find(category.id)
      featured = build_emoji('featured')

      first.update!(name: 'first admin name')
      second.update!(featured_emoji_id: featured.id)

      expect(category.reload).to have_attributes(name: 'first admin name', featured_emoji_id: featured.id)
    end

    it 'validates and persists in-place name edits without rewriting untouched fields' do
      category = described_class.create!(name: 'Original')
      described_class.create!(name: 'Taken')
      category.name.replace('Taken')

      expect { category.save! }.to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Name has already been taken')
      expect(described_class.find(category.id).name).to eq('Original')

      category.name.replace('Available')
      events = capture_notifications('sql.qsql') { category.save! }
      expect(events.map { |event| event.payload[:label] }).to include('CustomEmojiCategoryQueries::Update[name]')
      expect(category.reload.name).to eq('Available')
    end

    it 'keeps an assigned primary key and does not consume the sequence' do
      category = described_class.new(id: 9_001, name: 'Assigned')

      expect(category).to_not be_persisted
      category.save!

      expect(category.id).to eq(9_001)
      expect(category).to be_persisted
    end

    it 'rolls an insert back with the surrounding transaction' do
      expect do
        ApplicationRecord.transaction do
          described_class.create!(name: 'Rolled back')
          raise ActiveRecord::Rollback
        end
      end.to not_change(described_class, :count)
    end

    it 'rolls an update and a destroy back with the surrounding transaction' do
      category = described_class.create!(name: 'Kept')

      ApplicationRecord.transaction do
        category.update!(name: 'Changed then rolled back')
        category.destroy!
        raise ActiveRecord::Rollback
      end

      expect(category.reload).to have_attributes(name: 'Kept')
      expect(category).to be_persisted
    end
  end

  describe '.find' do
    it 'returns a persisted value object' do
      category = described_class.create!(name: 'Find me')

      found = described_class.find(category.id.to_s)

      expect(found).to eq(category)
      expect(found).to be_persisted
      expect(found.name).to eq('Find me')
    end

    it 'raises the stock RecordNotFound messages' do
      expect { described_class.find(999_999) }
        .to raise_error(ActiveRecord::RecordNotFound, "Couldn't find CustomEmojiCategory with 'id'=999999")
      expect { described_class.find(nil) }
        .to raise_error(ActiveRecord::RecordNotFound, "Couldn't find CustomEmojiCategory without an ID")
    end

    it 'supports the stock array and multiple-id forms' do
      first = described_class.create!(name: 'One')
      second = described_class.create!(name: 'Two')

      expect(described_class.find([first.id, second.id])).to contain_exactly(first, second)
      expect(described_class.find(first.id, second.id)).to contain_exactly(first, second)
      expect(described_class.find([])).to eq([])
    end
  end

  describe 'category lookup and creation' do
    it 'looks categories up by exact name or ID' do
      category = described_class.create!(name: 'Lookup')

      expect(described_class.named('Lookup')).to eq(category)
      expect(described_class.named('missing')).to be_nil
      expect(described_class.lookup(category.id)).to eq(category)
    end

    it 'finds before creating and returns an invalid unsaved record without the bang' do
      existing = described_class.create!(name: 'Existing')
      found = nil

      expect { found = described_class.find_or_create_named!('Existing') }
        .to not_change(described_class, :count)
      expect(found).to eq(existing)

      invalid = described_class.find_or_create_named('')
      expect(invalid).to_not be_persisted
      expect(invalid.errors.full_messages).to eq(["Name can't be blank"])
    end

  end

  describe 'standalone category persistence', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'does not open a standalone transaction for an unchanged category' do
      with_standalone_writer do |source|
        category = described_class.create!(name: 'No change')
        expect(source).not_to receive(:transaction)

        expect(category.update!(name: category.name)).to be(true)
      end
    end

    it 'recovers from a unique-index conflict on a standalone writer transaction' do
      with_standalone_writer do |source|
        existing = described_class.create!(id: 9_001, name: 'Concurrent')

        # Model reads just before another writer's insert became visible, then
        # let PostgreSQL raise the real uniqueness error inside the savepoint.
        allow(described_class).to receive(:named).with(existing.name).and_return(nil)
        allow(CustomEmojiCategoryQueries::Uniqueness).to receive(:call).and_return(nil)

        source.transaction do
          recovered = described_class.find_or_create_named!(existing.name)
          expect(recovered).to eq(existing)
          recovered.update!(name: 'Renamed')
          expect(recovered.reload.name).to eq('Renamed')
        end
        expect(described_class.count).to eq(1)
        existing.destroy!
        expect(described_class.count).to eq(0)
      end
    end
  end

  describe 'admin category list' do
    it 'lists the complete category set alphabetically' do
      zebra = described_class.create!(name: 'Zebra')
      alpha = described_class.create!(name: 'Alpha')

      expect(described_class.alphabetic).to eq([alpha, zebra])
    end

    it 'reads the current list and count after deleting a category' do
      category = described_class.create!(name: 'Counted')
      expect(described_class.alphabetic).to eq([category])
      expect { category.destroy! }.to change(described_class, :count).from(1).to(0)
      expect(described_class.alphabetic).to be_empty
      expect(described_class.named('Counted')).to be_nil
    end
  end

  describe 'emoji relationships' do
    it 'keeps emoji rows when the category is destroyed' do
      category = described_class.create!(name: 'Detach')
      emoji = build_emoji('detached', category_id: category.id)

      category.destroy!

      expect(emoji.reload.category_id).to eq(category.id)
      expect(emoji.category).to be_nil
    end

    it 'refreshes a loaded category when its FK changes and reuses it when the FK is unchanged' do
      first = described_class.create!(name: 'First')
      second = described_class.create!(name: 'Second')
      emoji = build_emoji('reassigned', category_id: first.id)
      described_class.preload([emoji])

      expect(emoji.category).to eq(first)
      allow(described_class).to receive(:lookup).and_call_original
      emoji.update!(category_id: second.id)
      loaded = emoji.category
      emoji.category_id = second.id.to_s

      expect(loaded).to eq(second)
      expect(emoji.category).to equal(loaded)
      emoji.update!(category_id: nil)
      expect(emoji.category).to be_nil
      expect(described_class).to have_received(:lookup).once
      expect(described_class).to have_received(:lookup).with(second.id)
    end

    it 'reads the in-memory FK after rollback and the committed FK after reload' do
      first = described_class.create!(name: 'Committed')
      second = described_class.create!(name: 'Rolled back')
      emoji = build_emoji('rollback_category', category_id: first.id)
      expect(emoji.category).to eq(first)

      ApplicationRecord.transaction(requires_new: true) do
        emoji.update!(category_id: second.id)
        expect(emoji.category).to eq(second)
        raise ActiveRecord::Rollback
      end

      expect(emoji.category).to eq(second)
      expect(emoji.reload.category).to eq(first)
    end

    it 'keeps the assigned category cached when autosave fills in its FK' do
      category = described_class.new(name: 'Autosaved')
      emoji = build_emoji('autosaved_category', category: category)

      expect(category).to be_persisted
      expect(emoji.category_id).to eq(category.id)
      expect(emoji.category).to equal(category)
    end

    it 'does not autosave a pending category after the FK has been retargeted' do
      category = described_class.create!(name: 'Existing')
      pending = described_class.new(name: 'Pending')
      emoji = Fabricate.build(:custom_emoji, category: pending)
      expect(emoji.category).to equal(pending)

      emoji.update!(category_id: category.id)

      expect(pending).to be_new_record
      expect(emoji.category).to eq(category)
      expect(emoji.reload.category_id).to eq(category.id)
    end

    it 'detaches and reattaches through the admin batch form' do
      category = described_class.create!(name: 'Batch')
      emoji = build_emoji('batch', category_id: category.id)
      admin = Fabricate(:admin_user)

      Form::CustomEmojiBatch.new(
        current_account: admin.account,
        action: 'update',
        custom_emoji_ids: [emoji.id]
      ).save
      expect(emoji.reload.category_id).to be_nil

      Form::CustomEmojiBatch.new(
        current_account: admin.account,
        action: 'update',
        custom_emoji_ids: [emoji.id],
        category_name: category.name
      ).save
      expect(emoji.reload.category_id).to eq(category.id)
    end

    it 'keeps the featured foreign key and nullifies it when the emoji is destroyed' do
      category = described_class.create!(name: 'Featured')
      emoji = build_emoji('featured')

      category.update!(featured_emoji: emoji)
      expect(category.reload.featured_emoji_id).to eq(emoji.id)

      emoji.destroy!
      expect(category.reload.featured_emoji_id).to be_nil
    end

    it 'exports only the selected category across multiple batches' do
      category = described_class.create!(name: 'Export')
      first = build_emoji('first', category_id: category.id)
      second = build_emoji('second', category_id: category.id)
      build_emoji('elsewhere')

      expect(CustomEmoji.each_for_export(category_id: category.id, batch_size: 1).to_a).to eq([first, second])
    end
  end

  describe 'cache callback' do
    it 'clears the entity cache when the category assignment commits' do
      category = described_class.create!(name: 'Cache')
      emoji = build_emoji('cache')
      key = EntityCache.instance.to_key(:emoji, emoji.shortcode, nil)
      Rails.cache.write(key, 'cached')

      emoji.update!(category_id: category.id)

      expect(Rails.cache.read(key)).to be_nil
    end
  end
end
