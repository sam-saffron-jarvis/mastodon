# frozen_string_literal: true

module StorageUpgrade
  BATCH_SIZE = 1_000

  def self.each_account(&block)
    each_batch(Queries::Accounts) do |rows|
      rows.each { |row| block.call(Account.instantiate(row.account_attributes)) }
    end
  end

  def self.each_custom_emoji(&block)
    each_record(Queries::CustomEmojis, CustomEmoji, &block)
  end

  def self.each_media_attachment(&block)
    each_record(Queries::MediaAttachments, MediaAttachment, &block)
  end

  def self.each_preview_card(&block)
    each_record(Queries::PreviewCards, PreviewCard, &block)
  end

  def self.each_record(query, model)
    each_batch(query) do |rows|
      rows.each { |row| yield model.instantiate(row.to_h) }
    end
  end
  private_class_method :each_record

  def self.each_batch(query)
    statement = query
    binds = { limit: BATCH_SIZE }
    loop do
      rows = Account.read { |db| statement.call(db, **binds) }
      break if rows.empty?

      yield rows
      break if rows.size < BATCH_SIZE

      statement = query.variant(:after)
      binds[:after_id] = rows.last.id
    end
  end
  private_class_method :each_batch
end
