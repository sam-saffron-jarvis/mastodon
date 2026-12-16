# frozen_string_literal: true

module MediaMaintenance::Refresh
  def self.call(attachment)
    attachment.download_file!
    attachment.download_thumbnail!
    attachment.save
  end
end
