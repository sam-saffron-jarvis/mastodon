# frozen_string_literal: true

class ActivityPub::Activity::Add < ActivityPub::Activity
  def perform
    return if @json['target'].blank?

    case value_or_id(@json['target'])
    when @account.featured_collection_url
      case @object['type']
      when 'Hashtag'
        add_featured_tags
      else
        add_featured
      end
    when @account.collections_url
      add_collection
    else
      @collection = Collection.where(account_id: @account.id).find_by(uri: value_or_id(@json['target']))
      add_collection_item if @collection
    end
  end

  private

  def add_featured
    status = status_from_object

    return unless !status.nil? && status.account_id == @account.id && !@account.pinned?(status)

    StatusPin.create!(account_id: @account.id, status_id: status.id)
  end

  def add_featured_tags
    name = @object['name']&.delete_prefix('#')

    FeaturedTags.create!(@account, name) if name.present?
  end

  def add_collection
    ActivityPub::ProcessFeaturedCollectionService.new.call(@account, @object)
  end

  def add_collection_item
    ActivityPub::ProcessFeaturedItemService.new.call(@collection, @object)
  end
end
