# frozen_string_literal: true

module NativeAccountFeaturedTags
  Queries = NativeAccountFeaturedTagQueries

  module_function

  def load(account_id)
    owner, featured, tags = Qsql.with do |db|
      db.pipeline do |batch|
        [batch.call(Queries::Owner, account_id:), batch.call(Queries::Featured, account_id:),
         batch.call(Queries::Tags, account_id:)]
      end
    end

    row = owner.value
    return :account_not_found unless row

    account = Account.instantiate(row.attributes)
    return [] if account.unavailable?

    tags_by_id = tags.value.index_by(&:id)
    featured.value.map do |record|
      attributes = record.attributes
      tag = tags_by_id[attributes['tag_id'].to_i]
      return :missing_tag unless tag

      FeaturedTag.new(attributes, account:, tag: Tag.instantiate(tag.attributes))
    end
  end
end
