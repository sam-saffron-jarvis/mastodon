# frozen_string_literal: true

# Preview all emails at http://localhost:3000/rails/mailers/admin_mailer

class EmailSubscriptionMailerPreview < ActionMailer::Preview
  # Preview this email at http://localhost:3000/rails/mailers/email_subscription_mailer/confirmation
  def confirmation
    EmailSubscriptionMailer.with(subscription: EmailSubscription.latest!).confirmation
  end

  # Preview this email at http://localhost:3000/rails/mailers/email_subscription_mailer/notification
  def notification
    EmailSubscriptionMailer.with(subscription: EmailSubscription.latest!).notification(Status.recent_public_posts_for_email(limit: 5))
  end
end
