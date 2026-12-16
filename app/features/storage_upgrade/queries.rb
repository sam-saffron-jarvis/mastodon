# frozen_string_literal: true

module StorageUpgrade
  module Queries
    extend Qsql::Queries

    Accounts = many <<~SQL
      SELECT a.id, to_jsonb(a) - 'private_key' AS account_attributes
      FROM accounts a WHERE TRUE /*after*/ ORDER BY id LIMIT :limit
    SQL
    Accounts.optional(:after, 'AND id > :after_id')

    CustomEmojis = many 'SELECT * FROM custom_emojis WHERE TRUE /*after*/ ORDER BY id LIMIT :limit'
    CustomEmojis.optional(:after, 'AND id > :after_id')

    MediaAttachments = many 'SELECT * FROM media_attachments WHERE TRUE /*after*/ ORDER BY id LIMIT :limit'
    MediaAttachments.optional(:after, 'AND id > :after_id')

    PreviewCards = many 'SELECT * FROM preview_cards WHERE TRUE /*after*/ ORDER BY id LIMIT :limit'
    PreviewCards.optional(:after, 'AND id > :after_id')
  end
end
