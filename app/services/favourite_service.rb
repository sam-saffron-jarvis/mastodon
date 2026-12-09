# frozen_string_literal: true

class FavouriteService < BaseService
  include Authorization
  include Payloadable

  # Favourite a status and notify remote user
  # @param [Account] account
  # @param [Status] status
  # @return [FavouriteEntry]
  def call(account, status, standalone: false)
    authorize_with account, status, :favourite?

    favourite, created = FavouriteRepository.find_or_create_standalone!(account: account, status: status) if standalone
    return create_on_stock(account, status) unless favourite

    finish_creation(favourite, status) if created
    favourite
  end

  # Report whether the standalone lane completed (including a no-op hit).
  # A declined admission uses the stock writer, with the same authorized status.
  def create_with_native_target(account, target)
    status = target.status
    target.with_favourite_policy { authorize_with account, status, :favourite? }

    favourite, created = FavouriteRepository.find_or_create_standalone!(account: account, status: status) if target.available?
    unless favourite
      create_on_stock(account, status)
      return false
    end

    finish_creation(favourite, status, &target.method(:trend_quote)) if created
    true
  end

  private

  def create_on_stock(account, status)
    favourite = FavouriteRepository.find(account_id: account.id, status_id: status.id)
    return favourite if favourite

    FavouriteRepository.create!(account: account, status: status).tap { |entry| finish_creation(entry, status) }
  end

  def finish_creation(favourite, status, &quote_reader)
    Trends.statuses.register(status, &quote_reader)
    create_notification(favourite)
    increment_statistics
  end

  def create_notification(favourite)
    status = favourite.status

    if status.account.local?
      LocalNotificationWorker.perform_async(status.account_id, favourite.id, FavouriteEntry::ACTIVITY_TYPE, 'favourite')
    elsif status.account.activitypub?
      ActivityPub::DeliveryWorker.perform_async(build_json(favourite), favourite.account_id, status.account.inbox_url)
    end
  end

  def increment_statistics
    ActivityTracker.increment('activity:interactions')
  end

  def build_json(favourite)
    serialize_payload(favourite, ActivityPub::LikeSerializer).to_json
  end
end
