# frozen_string_literal: true

# Preview all emails at http://localhost:3000/rails/mailers/admin_mailer

class AdminMailerPreview < ActionMailer::Preview
  # Preview this email at http://localhost:3000/rails/mailers/admin_mailer/new_report
  def new_report
    AdminMailer.with(recipient: Account.single_user_owner).new_report(Report.first)
  end

  # Preview this email at http://localhost:3000/rails/mailers/admin_mailer/new_appeal
  def new_appeal
    AdminMailer.with(recipient: Account.single_user_owner).new_appeal(Appeal.first)
  end

  # Preview this email at http://localhost:3000/rails/mailers/admin_mailer/new_pending_account
  def new_pending_account
    AdminMailer.with(recipient: Account.single_user_owner).new_pending_account(UserRegistration::ReviewQueue.oldest_pending(limit: 1).first)
  end

  # Preview this email at http://localhost:3000/rails/mailers/admin_mailer/new_trends
  def new_trends
    AdminMailer.with(recipient: Account.single_user_owner).new_trends(PreviewCard.joins(:trend).limit(3), Tag.limit(3), Status.joins(:trend).where(reblog_of_id: nil).limit(3))
  end

  # Preview this email at http://localhost:3000/rails/mailers/admin_mailer/new_software_updates
  def new_software_updates
    AdminMailer.with(recipient: Account.single_user_owner).new_software_updates
  end

  # Preview this email at http://localhost:3000/rails/mailers/admin_mailer/new_critical_software_updates
  def new_critical_software_updates
    AdminMailer.with(recipient: Account.single_user_owner).new_critical_software_updates
  end

  # Preview this email at http://localhost:3000/rails/mailers/admin_mailer/auto_close_registrations
  def auto_close_registrations
    AdminMailer.with(recipient: Account.single_user_owner).auto_close_registrations
  end
end
