# frozen_string_literal: true

class RefollowWorker
  include Sidekiq::Worker

  sidekiq_options queue: 'pull', retry: false

  def perform(target_account_id)
    target_account = Account.find(target_account_id)
    return unless target_account.activitypub?

    rows = Account.read do |db|
      FederationAccountQueries::LocalFollowerRelationsForAccount.call(db, target_account_id: target_account.id)
    end
    rows.each do |row|
      follow = Follow.instantiate(row.follow_attributes)
      reblogs   = follow.show_reblogs?
      notify    = follow.notify?
      languages = follow.languages

      # Locally unfollow remote account
      follower = Account.instantiate(row.account_attributes)
      follower.unfollow!(target_account)

      # Schedule re-follow
      begin
        FollowService.new.call(follower, target_account, reblogs: reblogs, notify: notify, languages: languages, bypass_limit: true)
      rescue Mastodon::NotPermittedError, Mastodon::Persistence::RecordNotFound, Mastodon::UnexpectedResponseError, *Mastodon::HTTP_CONNECTION_ERRORS
        next
      end
    end
    nil
  end
end
