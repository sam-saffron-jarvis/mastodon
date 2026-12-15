# frozen_string_literal: true

class ActivityPub::Activity::Remove < ActivityPub::Activity
  def perform
    return if @json['target'].blank?

    case value_or_id(@json['target'])
    when @account.featured_collection_url
      case @object['type']
      when 'Hashtag'
        remove_featured_tags
      else
        remove_featured
      end
    when @account.collections_url
      remove_collection
    else
      @collection = Collection.owned_by_uri(account_id: @account.id, uri: @json['target'])

      remove_collection_item if @collection
    end
  end

  private

  def remove_featured
    status = status_from_uri(object_uri)

    return unless !status.nil? && status.account_id == @account.id

    pin = StatusPin.for_pair(account_id: @account.id, status_id: status&.id)
    pin&.destroy
  end

  def remove_featured_tags
    name = @object['name']&.delete_prefix('#')

    return if name.blank?

    featured_tag = FeaturedTags.find_by_tag_name(@account, name)
    FeaturedTags.destroy!(featured_tag) if featured_tag
  end

  def remove_collection
    collection = Collection.owned_by_uri(account_id: @account.id, uri: value_or_id(@object))

    collection&.destroy
  end

  def remove_collection_item
    collection_item = @collection.collection_items.by_uri(value_or_id(@object))

    collection_item&.destroy
  end
end
