# frozen_string_literal: true

require 'rails_helper'

RSpec.describe FilteredNotificationCleanupWorker do
  include NotificationFixtureHelpers

  def notifications_from(sender)
    stored_notifications(recipient).select { |notification| notification.from_account_id == sender.id }
  end

  describe '#perform' do
    let(:sender) { Fabricate(:account) }
    let(:recipient) { Fabricate(:account) }
    let(:bystander) { Fabricate(:account) }

    before do
      Fabricate(:notification, account: recipient, activity: Fabricate(:favourite, account: sender), filtered: true)
      Fabricate(:notification, account: recipient, activity: Fabricate(:favourite, account: bystander), filtered: true)
      Fabricate(:notification, account: recipient, activity: Fabricate(:follow, account: sender), filtered: true)
      Fabricate(:notification, account: recipient, activity: Fabricate(:favourite, account: bystander), filtered: true)
    end

    it 'deletes all filtered notifications to the account' do
      expect { described_class.new.perform(recipient.id, sender.id) }
        .to change { notifications_from(sender).count }.from(2).to(0)
        .and(not_change { notifications_from(bystander).count })
    end

    it 'keeps unfiltered rows and rows with the same sender but a different recipient', :aggregate_failures do
      visible = Fabricate(:notification, account: recipient, activity: Fabricate(:favourite, account: sender), filtered: false)
      foreign = Fabricate(:notification, activity: Fabricate(:favourite, account: sender), filtered: true)

      described_class.new.perform(recipient.id, [sender.id, sender.id])

      expect(Notifications.exists?(visible.id)).to be(true)
      expect(Notifications.exists?(foreign.id)).to be(true)
      expect(notifications_from(sender).map(&:id)).to eq([visible.id])
    end

    context 'when given an array of IDs as parameter' do
      let(:other_sender) { Fabricate(:account) }

      before do
        Fabricate(:notification, account: recipient, activity: Fabricate(:favourite, account: other_sender), filtered: true)
      end

      it 'deletes all filtered notifications to the account' do
        expect { described_class.new.perform(recipient.id, [sender.id, other_sender.id]) }
          .to change { notifications_from(sender).count }.from(2).to(0)
          .and change { notifications_from(other_sender).count }.from(1).to(0)
          .and(not_change { notifications_from(bystander).count })
      end
    end
  end
end
