import UIKit
import CoreLocation

/// Replace fixed storyboard rows with self-sizing, wrapping native labels.
@MainActor func layoutSettingsCell(_ cell: UITableViewCell, labels: [UILabel], accessory: UIView? = nil, bottom: Bool = true) {
    // Drops only constraints that reference these views, so UIKit's layout-margin constraints on the cell stay.
    LiquidGlass.dropConstraints(on: cell.contentView, referencing: labels + (accessory.map { [$0] } ?? []))
    for label in labels {
        NSLayoutConstraint.deactivate(label.constraints)
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textAlignment = .natural
    }
    let column = UIStackView(arrangedSubviews: labels)
    column.axis = .vertical
    column.spacing = 4
    accessory?.setContentHuggingPriority(.required, for: .horizontal)
    accessory?.setContentCompressionResistancePriority(.required, for: .horizontal)
    let row = UIStackView(arrangedSubviews: [column] + (accessory.map { [$0] } ?? []))
    row.spacing = 12
    row.alignment = .center
    row.translatesAutoresizingMaskIntoConstraints = false
    cell.contentView.addSubview(row)
    NSLayoutConstraint.activate([
        row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 12),
        row.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
        row.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
    ])
    if bottom { row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -12).isActive = true }
}

class LinkTableViewCell: UITableViewCell{
    @IBOutlet weak var linkInfoLable: UILabel!
    @IBOutlet weak var linkValueLable: UILabel!
    @IBOutlet weak var linkArrow: UIImageView!
    override func awakeFromNib() {
        super.awakeFromNib()
        MainActor.assumeIsolated { layoutSettingsCell(self, labels: [linkInfoLable, linkValueLable], accessory: linkArrow) }
    }
}

class StepperTableViewCell: UITableViewCell{
    @IBOutlet weak var stepperSliderInfoLabel: UILabel!
    @IBOutlet weak var stepperSliderValueLabel: UILabel!
    let slider = UISlider()
    private let sliderLayout = UILayoutGuide()

    override func awakeFromNib() {
        super.awakeFromNib()
        MainActor.assumeIsolated {
            layoutSettingsCell(self, labels: [stepperSliderInfoLabel, stepperSliderValueLabel], bottom: false)
            contentView.addLayoutGuide(sliderLayout)
            contentView.addSubview(slider)
            NSLayoutConstraint.activate([
                sliderLayout.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
                sliderLayout.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
                sliderLayout.topAnchor.constraint(equalTo: stepperSliderValueLabel.bottomAnchor, constant: 8),
                sliderLayout.heightAnchor.constraint(equalToConstant: 50),
                sliderLayout.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
            ])
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        contentView.layoutIfNeeded()
        // Reapply the resolved frame after presentation, even if its size stayed the same.
        slider.frame = sliderLayout.layoutFrame
        slider.setNeedsLayout()
    }
}

class SwitcherTableViewCell: UITableViewCell{
    @IBOutlet weak var switcherInfoLabel: UILabel!
    @IBOutlet weak var switcher:UISwitch!
    override func awakeFromNib() {
        super.awakeFromNib()
        MainActor.assumeIsolated { layoutSettingsCell(self, labels: [switcherInfoLabel], accessory: switcher) }
    }
}

class TextTableViewCell: UITableViewCell{
    @IBOutlet weak var textInfoLabel: UILabel!
    @IBOutlet weak var textValueLabel: UILabel!
    override func awakeFromNib() {
        super.awakeFromNib()
        MainActor.assumeIsolated { layoutSettingsCell(self, labels: [textInfoLabel, textValueLabel]) }
    }
}

class SettingsViewController: UIViewController, UITableViewDelegate, UITableViewDataSource, UIGestureRecognizerDelegate{
    @IBOutlet weak var settingsBar:UINavigationBar!
    @IBOutlet weak var settingsTable:UITableView!
    
    //userDefaults
    let userDefaults = UserDefaults.init(suiteName: "group.org.frcy.app.meteocool")
    
    //Kind of cells
    var stepperSliderCellThreshold: StepperTableViewCell!
    var stepperSliderCellTime: StepperTableViewCell!
    var switcherCell: SwitcherTableViewCell!
    var textCell: TextTableViewCell!
    var linkCell: LinkTableViewCell!
    
    var thresholdSliderLoad = false
    var timeSliderLoad = false

    // Step haptics before iOS 26, which has no native slider stops.
    private let stepFeedback = UISelectionFeedbackGenerator()
    private var dragStep = 0
    
    //Content
    private var header = [
        NSLocalizedString("notifications", comment: "header"),
        NSLocalizedString("notification_style_header", comment: "header"),
        NSLocalizedString("Map View", comment: "header"),
        NSLocalizedString("About", comment: "header")
    ]
    private var footer = [
        NSLocalizedString("notifications_explanation", comment: "footer"),
        NSLocalizedString("notification_style_footer", comment: "footer"),
        NSLocalizedString("footer_map_appearance_explanation", comment: "footer"),
        // Read from the bundle, not from the translations.
        // A version number typed into the translations went out of date.
        SettingsViewController.version
    ]

    /// Footer text such as `Version: 2.2`, built from the bundle's marketing version.
    private static var version: String {
        let marketing = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return NSLocalizedString("version_label", comment: "footer") + " " + marketing
    }
    private var dataPushNotification = [
        NSLocalizedString("Enable Notifications", comment: "dataPushNotification"),
        NSLocalizedString("Intensity Threshold", comment: "dataPushNotification"),
        NSLocalizedString("Notification Timeframe", comment: "dataPushNotification"),
        NSLocalizedString("mute_alerts", comment: "dataPushNotification")
    ]
    /// While "until the rain is over" looks for the rain to mute.
    private var muting = false
    /// Rows after the Live Activity preview image.
    private var dataNotificationStyle = [
        NSLocalizedString("live_activity", comment: "dataPushNotification"),
        NSLocalizedString("Show Meteorological Details", comment: "dataPushNotification"),
        // Last: left out where it is not offered.
        NSLocalizedString("storm_proximity_name", comment: "settings")
    ]

    /// The Live Activity as the App Store shows it, and how it behaves, above its switch.
    private lazy var liveActivityPreviewCell: UITableViewCell = {
        let cell = UITableViewCell()
        cell.selectionStyle = .none
        let image = UIImageView(image: UIImage(named: "LiveActivityPreview"))
        image.contentMode = .scaleAspectFit
        image.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(image)
        let caption = UILabel()
        caption.text = NSLocalizedString("live_activity_preview_caption", comment: "settings")
        caption.font = .preferredFont(forTextStyle: .footnote)
        caption.adjustsFontForContentSizeCategory = true
        caption.textColor = .secondaryLabel
        caption.numberOfLines = 0
        caption.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(caption)
        let margins = cell.contentView.layoutMarginsGuide
        let fill = image.widthAnchor.constraint(equalTo: margins.widthAnchor)
        fill.priority = .defaultHigh
        NSLayoutConstraint.activate([
            fill,
            image.widthAnchor.constraint(lessThanOrEqualTo: margins.widthAnchor),
            image.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
            image.heightAnchor.constraint(equalTo: image.widthAnchor, multiplier: 355.0 / 1089.0),
            image.centerXAnchor.constraint(equalTo: margins.centerXAnchor),
            image.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 16),
            caption.topAnchor.constraint(equalTo: image.bottomAnchor, constant: 12),
            caption.leadingAnchor.constraint(equalTo: image.leadingAnchor),
            caption.trailingAnchor.constraint(equalTo: image.trailingAnchor),
            caption.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -16),
        ])
        return cell
    }()
    private var dataMapView = [
        NSLocalizedString("Two-Finger Map Rotation", comment: "dataMapView"),
        NSLocalizedString("Auto-Zoom After Start", comment: "dataMapView"),
        NSLocalizedString("Base Map Layer", comment: "dataMapView"),
        NSLocalizedString("Radar Color Map", comment: "dataMapView")
    ]
    private var dataAboutLabel = [
        NSLocalizedString("Contribute on GitHub", comment: "dataAboutLabel"),
        NSLocalizedString("Feedback and Support", comment: "dataAboutLabel"),
        NSLocalizedString("imprint_privacy", comment: "dataAboutLabel"),
        NSLocalizedString("native_map_setting", comment: "dataAboutLabel"),
        NSLocalizedString("Mode", comment: "dataAboutLabel")
    ]
    private var intensity = [
        NSLocalizedString("Drizzle", comment: "intensity"),
        NSLocalizedString("Light rain", comment: "intensity"),
        NSLocalizedString("Rain", comment: "intensity"),
        NSLocalizedString("Intense Rain", comment: "intensity"),
        NSLocalizedString("Heavy Rain", comment: "intensity")
    ]
    
    //General View Things
    override func loadView() {
        super.loadView()
        self.view.addSubview(settingsBar)
        self.view.addSubview(settingsTable)
        
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        settingsTable.estimatedRowHeight = 100
        settingsTable.rowHeight = UITableView.automaticDimension
        if #available(iOS 26.0, *) {
            LiquidGlass.float(settingsBar, over: settingsTable, in: view)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: NSNotification.Name("SettingsChanged"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: MeteocoolEnvironment.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(SettingsViewController.willEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // The sheet's presentation transform can invalidate the slider geometry calculated during its animation.
        stepperSliderCellThreshold?.setNeedsLayout()
        stepperSliderCellTime?.setNeedsLayout()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard userDefaults?.bool(forKey: "pushNotification") == true else { return }
        if thresholdSliderLoad, stepperSliderCellThreshold.window != nil,
           Int(stepperSliderCellThreshold.slider.value.rounded()) != userDefaults?.integer(forKey: "intensityValue") {
            sliderCommitted(stepperSliderCellThreshold.slider)
        }
        if timeSliderLoad, stepperSliderCellTime.window != nil,
           Int(stepperSliderCellTime.slider.value.rounded()) != userDefaults?.integer(forKey: "timeBeforeValue") {
            sliderCommitted(stepperSliderCellTime.slider)
        }
    }

    //Return Back with Done
    @IBAction func doneSettings(_ sender: Any){
        self.dismiss(animated: true,completion:nil)
    }
    
    //Nuber of Selections
    func numberOfSections(in tableView: UITableView) -> Int {
        return header.count
    }
    
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if #available(iOS 26.0, *) {
            LiquidGlass.inset(settingsTable, below: settingsBar)
        }
    }

    //Number of Rows
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section{
        case 0: //Notification
            let pushNotification = userDefaults?.bool(forKey: "pushNotification")
            if pushNotification!{
                return dataPushNotification.count
            }
            else {
                return 1
            }
        case 1: //Notification style, only with notifications on
            let offered = MeteocoolEnvironment.current.hasExperimentalFeatures ? dataNotificationStyle.count : dataNotificationStyle.count - 1
            return notificationStyleShown ? 1 + offered : 0
        case 2: //Map View
            return dataMapView.count
        case 3: //About
            return dataAboutLabel.count
        default:
            return 0
        }
    }
    
    //Sections Header
    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if section == 1 && !notificationStyleShown { return nil }
        return header[section]
    }

    private var notificationStyleShown: Bool {
        userDefaults?.bool(forKey: "pushNotification") ?? false
    }

    // A hidden section must not leave its spacing behind.
    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        section == 1 && !notificationStyleShown ? .leastNonzeroMagnitude : UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        section == 1 && !notificationStyleShown ? .leastNonzeroMagnitude : UITableView.automaticDimension
    }
    
    //Selection Footer
    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 {
            if SharedNotificationManager.syncFailed {
                return NSLocalizedString("notification_sync_failed", comment: "")
            }
            if SharedNotificationManager.enabled {
                if !SharedNotificationManager.authorized || SharedLocationUpdater.authorizationStatus != .authorizedAlways {
                    return NSLocalizedString("notification_permissions_help", comment: "")
                }
                return NSLocalizedString("meteorological_details_help", comment: "")
            }
        }
        if section == 1 && !notificationStyleShown { return nil }
        return footer[section]
    }
    
    //Table Content
    func tableView(_ tableView: UITableView,cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        // kind of cells
        switcherCell = tableView.dequeueReusableCell(withIdentifier: "switcherCell") as? SwitcherTableViewCell
        textCell = tableView.dequeueReusableCell(withIdentifier: "textCell") as? TextTableViewCell
        linkCell = tableView.dequeueReusableCell(withIdentifier: "linkCell") as? LinkTableViewCell
        
        //returnCell = (textCell)!
        switch indexPath.section{
        case 0: //Push Notification
            switch indexPath.row {
            case 0: //Notificatino On/Off
                switcherCell.switcherInfoLabel.text = dataPushNotification[indexPath.row]
                switcherCell.switcher.accessibilityLabel = dataPushNotification[indexPath.row]
                switcherCell.switcher.setOn((userDefaults?.bool(forKey: "pushNotification"))!, animated: false)
                switcherCell.switcher.tag = Int(String(indexPath.section)+String(indexPath.row))!
                switcherCell.switcher.addTarget(self, action: #selector(switchChanged(_:)), for: .valueChanged)
                return switcherCell
            case 1: //Intensity, Threshold
                if !thresholdSliderLoad{
                    stepperSliderCellThreshold = tableView.dequeueReusableCell(withIdentifier: "stepperSliderCell") as? StepperTableViewCell
                    let stepperSliderViewThreshold = stepperSliderCellThreshold.slider
                    configure(stepperSliderViewThreshold, steps: intensity.count)
                    stepperSliderViewThreshold.tag = 5
                    stepperSliderViewThreshold.accessibilityLabel = dataPushNotification[indexPath.row]
                    stepperSliderCellThreshold.stepperSliderInfoLabel.text = dataPushNotification[indexPath.row]
                    thresholdSliderLoad = true
                }
                syncThresholdSlider()
                return stepperSliderCellThreshold
            case 2: //Time before
                if !timeSliderLoad{
                    stepperSliderCellTime = tableView.dequeueReusableCell(withIdentifier: "stepperSliderCell") as? StepperTableViewCell
                    let stepperSliderViewTime = stepperSliderCellTime.slider
                    configure(stepperSliderViewTime, steps: 9)
                    stepperSliderViewTime.tag = 9
                    stepperSliderViewTime.accessibilityLabel = dataPushNotification[indexPath.row]
                    stepperSliderCellTime.stepperSliderInfoLabel.text = dataPushNotification[indexPath.row]
                    timeSliderLoad = true
                }
                syncTimeSlider()
                return stepperSliderCellTime
            case 3: //Mute
                return muteCell()
            default:
                print("This should not happen...")
                return textCell
            }
        case 2: //Map View
            switch indexPath.row {
            case 0: //Map Rotation
                switcherCell.switcherInfoLabel.text = dataMapView[indexPath.row]
                switcherCell.switcher.accessibilityLabel = dataMapView[indexPath.row]
                switcherCell.switcher.setOn((userDefaults?.bool(forKey: "mapRotation"))!, animated: false)
                switcherCell.switcher.tag = Int(String(indexPath.section)+String(indexPath.row))!
                switcherCell.switcher.addTarget(self, action: #selector(switchChanged(_:)), for: .valueChanged)
                return switcherCell
            case 1: //Auto Zoom
                switcherCell.switcherInfoLabel.text = dataMapView[indexPath.row]
                switcherCell.switcher.accessibilityLabel = dataMapView[indexPath.row]
                switcherCell.switcher.setOn((userDefaults?.bool(forKey: "autoZoom"))!, animated: false)
                switcherCell.switcher.tag = Int(String(indexPath.section)+String(indexPath.row))!
                switcherCell.switcher.addTarget(self, action: #selector(switchChanged(_:)), for: .valueChanged)
                return switcherCell
            case 2: //Base Layer
                linkCell.linkInfoLable.text = dataMapView[indexPath.row]
                linkCell.linkValueLable.text = BaseLayerMappingViewController.name((userDefaults?.string(forKey: "baseLayer"))!)
                return linkCell
            case 3: //Radar Color Map
                linkCell.linkInfoLable.text = dataMapView[indexPath.row]
                linkCell.linkValueLable.text = NSLocalizedString((userDefaults?.string(forKey: "radarColorMapping"))!, comment: "radarColorMapping")
                return linkCell
            default:
                print("This should not happen...")
                return textCell
            }
        case 1: //Notification style
            guard indexPath.row > 0 else { return liveActivityPreviewCell }
            let title = dataNotificationStyle[indexPath.row - 1]
            switcherCell.switcherInfoLabel.text = title
            switcherCell.switcher.accessibilityLabel = title
            let on = switch indexPath.row {
            case 1: SharedLiveActivities.preferred
            case 3: StormProximityConsent.isOn
            default: userDefaults?.bool(forKey: "withDBZ") ?? false
            }
            switcherCell.switcher.setOn(on, animated: false)
            switcherCell.switcher.tag = Int(String(indexPath.section)+String(indexPath.row))!
            switcherCell.switcher.addTarget(self, action: #selector(switchChanged(_:)), for: .valueChanged)
            return switcherCell
        case 3: //About
            switch indexPath.row {
            case 3: //Native Map, next to the deployment switch below
                switcherCell.switcherInfoLabel.text = dataAboutLabel[indexPath.row]
                switcherCell.switcher.accessibilityLabel = dataAboutLabel[indexPath.row]
                switcherCell.switcher.setOn(userDefaults?.bool(forKey: NativeMapView.settingKey) ?? false, animated: false)
                switcherCell.switcher.tag = Int(String(indexPath.section)+String(indexPath.row))!
                switcherCell.switcher.addTarget(self, action: #selector(switchChanged(_:)), for: .valueChanged)
                return switcherCell
            case 4: // Mode: the deployment (`MeteocoolEnvironment`)
                linkCell.linkInfoLable.text = dataAboutLabel[indexPath.row]
                linkCell.linkValueLable.text = EnvironmentPickerViewController.title(of: MeteocoolEnvironment.current)
                return linkCell
            default: //Feedack and Links to Websides
                linkCell.linkInfoLable.text = dataAboutLabel[indexPath.row]
                linkCell.linkValueLable.text = ""
                return linkCell
            }
        default:
            print("This should not happen...")
            return textCell
        }
        
        
    }
    
    private func configure(_ slider: UISlider, steps: Int) {
        slider.maximumValue = Float(steps - 1)
        if #available(iOS 26.0, *) {
            // Native stops snap and tick on every step.
            slider.trackConfiguration = .init(numberOfTicks: steps)
        }
        slider.isContinuous = true
        slider.addTarget(self, action: #selector(sliderTouchedDown(_:)), for: .touchDown)
        slider.addTarget(self, action: #selector(sliderChanged(_:event:)), for: .valueChanged)
        slider.addTarget(self, action: #selector(sliderCommitted(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        let tap = UITapGestureRecognizer(target: self, action: #selector(sliderTrackTapped(_:)))
        tap.delegate = self
        tap.cancelsTouchesInView = false
        slider.addGestureRecognizer(tap)

        slider.maximumTrackTintColor = .tertiarySystemFill
        slider.minimumTrackTintColor = .tintColor
        slider.thumbTintColor = .tintColor
    }

    //Cell Height
    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        return UITableView.automaticDimension
    }
    
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        
        if (indexPath.section == 2 && indexPath.row == 2){ // Base Layer
            performSegue(withIdentifier: "baseLayerMappingView", sender: self)
        }
        if (indexPath.section == 2 && indexPath.row == 3){ // Color Mapping
            performSegue(withIdentifier: "radarColorMappingView", sender: self)
        }
        if (indexPath.section == 3 && indexPath.row == 0){
            if let url = URL(string: "https://github.com/meteocool/ios") {
                UIApplication.shared.open(url)
            }
        }
        if (indexPath.section == 3 && indexPath.row == 1){ //Feedback
            let mailAdress = "support@meteocool.com"
            let mailBody = NSLocalizedString("feedback_body", comment: "mail")
            // XXX store version number somewhere central
            let mailSubject = "iOS App Feedback (\(Self.version))"

            if let url = URL(string: "mailto:\(mailAdress)?subject=\(mailSubject.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!)&body=\(mailBody.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!)") {
                UIApplication.shared.open(url)
            }
        }
        if (indexPath.section == 3 && indexPath.row == 2){
            if let url = URL(string: "https://meteocool.com/privacy.html") {
                UIApplication.shared.open(url)
            }
        }
        if (indexPath.section == 3 && indexPath.row == 4){ // Mode
            present(UINavigationController(rootViewController: EnvironmentPickerViewController()), animated: true)
        }
    }
    
    /// Mute Alerts: whether and until when, and a pull-down menu with the
    /// mute's lengths and Unmute (AlertMuteManager).
    private func muteCell() -> UITableViewCell {
        let cell = UITableViewCell()
        cell.selectionStyle = .none
        let mute = SharedAlertMute.current
        let title = UILabel()
        title.text = dataPushNotification[3]
        let detail = UILabel()
        detail.text = mute.map(AlertMuteManager.describe)
        detail.isHidden = mute == nil

        var configuration = UIButton.Configuration.plain()
        configuration.title = NSLocalizedString(mute == nil ? "mute_off" : "mute_on", comment: "settings")
        configuration.indicator = .popup
        configuration.showsActivityIndicator = muting
        configuration.contentInsets.trailing = 0
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .preferredFont(forTextStyle: .body)
            return attributes
        }
        let button = UIButton(configuration: configuration)
        button.isEnabled = !muting
        button.showsMenuAsPrimaryAction = true
        button.menu = SharedAlertMute.menu { [weak self] length in self?.mute(length) }
        button.accessibilityLabel = title.text
        button.accessibilityValue = detail.text ?? configuration.title
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        layoutSettingsCell(cell, labels: [title, detail], accessory: button)
        detail.font = .preferredFont(forTextStyle: .subheadline)
        detail.textColor = .secondaryLabel
        return cell
    }

    private func mute(_ length: AlertMute.Length) {
        muting = true
        settingsTable.reloadData()
        Task {
            let outcome = await SharedAlertMute.mute(length)
            muting = false
            settingsTable.reloadData()
            if let alert = AlertMuteManager.alert(for: outcome) { present(alert, animated: true) }
        }
    }

    @objc func willEnterForeground() {
        SharedNotificationManager.refreshAuthorization()
        settingsTable.reloadData()
    }

    private func permissionHelp() {
        let alert = UIAlertController(title: NSLocalizedString("notification_permissions_title", comment: ""),
                                      message: NSLocalizedString("notification_permissions_help", comment: ""), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("Change in Settings", comment: ""), style: .default) { _ in
            UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
        })
        alert.addAction(UIAlertAction(title: NSLocalizedString("Dismiss", comment: ""), style: .cancel))
        present(alert, animated: true)
    }

    @objc func switchChanged(_ sender: UISwitch) {
        switch sender.tag {
        case 20:
            userDefaults?.set(sender.isOn, forKey: "mapRotation")
            NotificationCenter.default.post(name: NSNotification.Name("SettingsChanged"), object: nil)
        case 33:
            userDefaults?.set(sender.isOn, forKey: NativeMapView.settingKey)
            NotificationCenter.default.post(name: NSNotification.Name("SettingsChanged"), object: nil)
        case 21:
            userDefaults?.set(sender.isOn, forKey: "autoZoom")
            if sender.isOn {
                SharedLocationUpdater.requestAuthorization({ [weak self] granted, _ in
                    self?.userDefaults?.set(granted, forKey: "autoZoom")
                    self?.settingsTable.reloadData()
                    if !granted { self?.permissionHelp() }
                })
            }
        case 0:
            if !sender.isOn {
                SharedNotificationManager.disable()
            } else {
                SharedNotificationManager.registerForPushNotifications { [weak self] granted, _ in
                    guard let self else { return }
                    guard granted else {
                        self.settingsTable.reloadData()
                        self.permissionHelp()
                        return
                    }
                    SharedLocationUpdater.requestAuthorization({ [weak self] locationGranted, _ in
                        guard let self else { return }
                        if locationGranted {
                            SharedLocationUpdater.requestBackgroundAuthorization()
                            SharedLocationUpdater.refreshNotificationRegistration()
                        } else {
                            self.permissionHelp()
                        }
                        self.settingsTable.reloadData()
                    })
                }
            }
        case 12:
            userDefaults?.set(sender.isOn, forKey: "withDBZ")
            SharedLocationUpdater.refreshNotificationRegistration()
        case 11:
            userDefaults?.set(sender.isOn, forKey: "liveActivity")
            SharedLiveActivities.settingChanged()
        case 13:
            // On only through the page that says what it does and sends; the switch goes back until then.
            if sender.isOn { askForStormProximity() } else { StormProximityConsent.set(false) }
        default:
            assertionFailure("Unknown settings switch")
        }
        settingsTable.reloadData()
    }

    private func syncThresholdSlider() {
        guard thresholdSliderLoad, !stepperSliderCellThreshold.slider.isTracking else { return }
        let index = min(max(userDefaults?.integer(forKey: "intensityValue") ?? 1, 0), intensity.count - 1)
        stepperSliderCellThreshold.slider.value = Float(index)
        updateSliderLabel(stepperSliderCellThreshold.slider)
    }

    private func syncTimeSlider() {
        guard timeSliderLoad, !stepperSliderCellTime.slider.isTracking else { return }
        let index = min(max(userDefaults?.integer(forKey: "timeBeforeValue") ?? 2, 0), 8)
        stepperSliderCellTime.slider.value = Float(index)
        updateSliderLabel(stepperSliderCellTime.slider)
    }

    private func askForStormProximity() {
        let page = Pages.stormProximity { done in
            StormProximityConsent.set(true)
            // To follow the phone in the pocket: asks only where iOS has not asked before.
            SharedLocationUpdater.requestBackgroundAuthorization()
            done(true, nil)
        }
        present(OnboardingViewController(pages: [page]) { [weak self] in
            self?.settingsTable.reloadData()
        }, animated: true)
    }

    private func updateSliderLabel(_ sender: UISlider) {
        let index = Int(sender.value.rounded())
        switch sender.tag {
        case 5:
            let text = intensity[index]
            stepperSliderCellThreshold.stepperSliderValueLabel.text = text
            sender.accessibilityValue = text
        case 9:
            let text = "\((index + 1) * 5) min"
            stepperSliderCellTime.stepperSliderValueLabel.text = text
            sender.accessibilityValue = text
        default:
            assertionFailure("Unknown settings slider")
        }
    }

    @objc private func sliderTouchedDown(_ sender: UISlider) {
        dragStep = Int(sender.value.rounded())
        stepFeedback.prepare()
    }

    @objc private func sliderChanged(_ sender: UISlider, event: UIEvent?) {
        if #unavailable(iOS 26.0), event?.allTouches?.isEmpty == false {
            let step = Int(sender.value.rounded())
            if step != dragStep {
                dragStep = step
                stepFeedback.selectionChanged()
            }
        }
        updateSliderLabel(sender)
        // Touch gestures commit on release. Accessibility adjustments and
        // track taps send valueChanged without touches and commit immediately.
        if event?.allTouches?.isEmpty != false {
            sliderCommitted(sender)
        }
    }

    @objc private func sliderCommitted(_ sender: UISlider) {
        sender.value = sender.value.rounded()
        updateSliderLabel(sender)
        let key: String
        switch sender.tag {
        case 5: key = "intensityValue"
        case 9: key = "timeBeforeValue"
        default:
            assertionFailure("Unknown settings slider")
            return
        }
        let index = Int(sender.value)
        guard userDefaults?.integer(forKey: key) != index else { return }
        userDefaults?.set(index, forKey: key)
        SharedLocationUpdater.refreshNotificationRegistration()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let slider = gestureRecognizer.view as? UISlider else { return true }
        let track = slider.trackRect(forBounds: slider.bounds)
        let thumb = slider.thumbRect(forBounds: slider.bounds, trackRect: track, value: slider.value)
        // Leave thumb tracking entirely to UISlider.
        return !thumb.contains(touch.location(in: slider))
    }

    @objc private func sliderTrackTapped(_ gesture: UITapGestureRecognizer) {
        guard let slider = gesture.view as? UISlider else { return }
        let track = slider.trackRect(forBounds: slider.bounds)
        let start = slider.thumbRect(forBounds: slider.bounds, trackRect: track, value: slider.minimumValue).midX
        let end = slider.thumbRect(forBounds: slider.bounds, trackRect: track, value: slider.maximumValue).midX
        guard start != end else { return }
        let fraction = min(max((gesture.location(in: slider).x - start) / (end - start), 0), 1)
        slider.setValue((slider.minimumValue + Float(fraction) * (slider.maximumValue - slider.minimumValue)).rounded(), animated: true)
        slider.sendActions(for: .valueChanged)
    }
    
    @objc func reload(){
        syncThresholdSlider()
        syncTimeSlider()
        settingsTable.reloadData()
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
    }
    
}
