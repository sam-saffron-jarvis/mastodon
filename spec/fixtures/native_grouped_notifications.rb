# frozen_string_literal: true

module NativeGroupedNotificationsFixture
  def build_grouped_notification_candidates(viewer)
    status = Fabricate(:status, account: viewer)
    first, second, third, suspended, deleting = Fabricate.times(5, :account)
    signup, later_signup = Fabricate.times(2, :account, display_name: 'New <friend> & neighbour')
    suspended.update!(suspended_at: Time.current)
    deleting.update!(requested_deletion_at: Time.current)

    rows = {}
    rows[:first_favourite] = candidate_notification(viewer, :favourite, Fabricate(:favourite, account: first, status:), 'favourite-candidate')
    rows[:first_follow] = candidate_notification(viewer, :follow, Fabricate(:follow, account: first, target_account: viewer), 'follow-candidate')
    rows[:suspended_favourite] = candidate_notification(viewer, :favourite, Fabricate(:favourite, account: suspended, status:), 'favourite-candidate')
    rows[:second_follow] = candidate_notification(viewer, :follow, Fabricate(:follow, account: second, target_account: viewer), 'follow-candidate')
    rows[:second_favourite] = candidate_notification(viewer, :favourite, Fabricate(:favourite, account: second, status:), 'favourite-candidate')
    rows[:filtered_favourite] = candidate_notification(viewer, :favourite, Fabricate(:favourite, account: third, status:), 'favourite-candidate', filtered: true)
    rows[:deleted_favourite] = candidate_notification(viewer, :favourite, Fabricate(:favourite, account: deleting, status:), 'favourite-candidate')
    rows[:legacy_follow] = candidate_notification(viewer, :follow, Fabricate(:follow, account: third, target_account: viewer), 'follow-candidate').tap { |notification| notification.update_column(:type, nil) }
    rows[:signup] = candidate_notification(viewer, :'admin.sign_up', signup, 'signup-candidate')
    rows[:later_signup] = candidate_notification(viewer, :'admin.sign_up', later_signup, 'signup-candidate')
    rows[:report] = candidate_notification(viewer, :'admin.report', Fabricate(:report, account: third, target_account: signup))
    rows[:follow_request] = candidate_notification(viewer, :follow_request, Fabricate(:follow_request, account: signup, target_account: viewer))
    rows
  end

  def candidate_notification(viewer, type, activity, group_key = nil, filtered: false)
    Fabricate(:notification, account: viewer, type:, activity:, group_key:, filtered:)
  end
end
