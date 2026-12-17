# frozen_string_literal: true

# The retired AnnouncementReaction model was only ever created through this
# fabricator. Keep `Fabricate(:announcement_reaction)` meaning "one committed
# row" by inserting through the replacement module, and keep `Fabricate.build`
# an ActiveModel record so the validation specs still exercise the stock rules.
class FabricatedAnnouncementReaction < AnnouncementReactions::Reaction
  attr_reader :id, :account, :announcement

  def account=(account)
    @account = account
    self.account_id = account&.id
  end

  def announcement=(announcement)
    @announcement = announcement
    self.announcement_id = announcement&.id
  end

  # Stock's create bound the given `created_at` and stamped only `updated_at`;
  # the grouped read orders by MIN(created_at), so keep the override exact.
  attr_writer :created_at

  def save!(**)
    persist!(validate: true)
    self
  end

  # `duplicate_record` in the maintenance spec seeds a second row after
  # dropping the unique index, exactly as stock's `save(validate: false)` did.
  def save(validate: true)
    persist!(validate:)
    true
  end

  def destroy!
    AnnouncementReactions.destroy!(id:, announcement_id:, name:)
    @id = nil
    self
  end

  private

  def persist!(validate:)
    account.save! if account.new_record?
    announcement.save! if announcement.new_record?

    self.account_id = account.id
    self.announcement_id = announcement.id
    @id = validate ? AnnouncementReactions.create!(account_id:, announcement_id:, name:) : insert_without_validation
    restamp_created_at!
    self
  end

  def insert_without_validation
    now = Time.now.utc.floor(6)
    ActiveRecord::Base.connection.select_value(
      ActiveRecord::Base.sanitize_sql_array(
        ['INSERT INTO announcement_reactions (account_id, announcement_id, name, custom_emoji_id, created_at, updated_at)
          VALUES (?, ?, ?, ?, ?, ?) RETURNING id',
         account_id, announcement_id, name, custom_emoji_id, now, now]
      )
    )
  end

  def restamp_created_at!
    return unless @created_at

    ActiveRecord::Base.connection.exec_update(
      ActiveRecord::Base.sanitize_sql_array(
        ['UPDATE announcement_reactions SET created_at = ? WHERE id = ?', @created_at, @id]
      ), 'AnnouncementReaction fabricator'
    )
  end
end

Fabricator(:announcement_reaction, from: FabricatedAnnouncementReaction) do
  account { Fabricate.build(:account) }
  announcement { Fabricate.build(:announcement) }
  name { Fabricate(:custom_emoji).shortcode }
end
