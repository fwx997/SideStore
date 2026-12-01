//
//  ErrorDetailsViewController.swift
//  AltStore
//
//  Created by Riley Testut on 10/5/22.
//  Copyright © 2022 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit

class ErrorDetailsViewController: UIViewController
{
    var loggedError: LoggedError?

    @IBOutlet private var textView: UITextView!

    override func viewDidLoad()
    {
        super.viewDidLoad()
        SettingsPageStyle.system.apply(to: self.navigationItem, tintColor: .altPrimary)

        if let error = self.loggedError?.error
        {
            self.title = error.localizedErrorCode

            let font = self.textView.font ?? UIFont.preferredFont(forTextStyle: .body)
            let detailedDescription = error.formattedDetailedDescription(with: font)
            let summary = SigningErrorLocalization.message(for: error as NSError)
            let description = NSMutableAttributedString(
                string: summary + "\n\n" + NSLocalizedString("Technical Details", comment: "Error log") + "\n\n",
                attributes: [.font: font, .foregroundColor: UIColor.label])
            description.append(detailedDescription)
            self.textView.attributedText = description
        }
        else
        {
            self.title = NSLocalizedString("Error Details", comment: "")
        }

        self.navigationController?.navigationBar.tintColor = .altPrimary

        self.textView.isScrollEnabled = true
        self.textView.alwaysBounceVertical = true
        self.textView.showsVerticalScrollIndicator = true

        #if !os(tvOS)
        if let sheetController = self.navigationController?.sheetPresentationController
        {
            sheetController.detents = [.medium(), .large()]
            sheetController.selectedDetentIdentifier = .medium
            sheetController.prefersGrabberVisible = true
        }
        #endif
    }

    override func viewDidLayoutSubviews()
    {
        super.viewDidLayoutSubviews()

        self.textView.textContainerInset.left = self.view.layoutMargins.left
        self.textView.textContainerInset.right = self.view.layoutMargins.right
    }
}
