//
//  LicenceViewController.swift
//  meteocool
//
//  Data Licences: the data sources and the open-source licences, linked
//  from the map's bottom-right corner as Apple's Maps links its own.
//

import UIKit

/// A source of data or artwork the app shows, with its licence and the licence URL.
/// The app hides the web map's attribution, so `all` is the app's credit.
/// Keep it in sync with core's `layers/attributions.ts` and the imprint's `#data`.
struct DataSource {
    let name: String
    let detailKey: String
    let url: String

    static let all = [
        DataSource(name: "© Deutscher Wetterdienst (DWD)", detailKey: "source_dwd",
                   url: "https://www.dwd.de/EN/service/copyright/copyright_node.html"),
        DataSource(name: "© MeteoSwiss", detailKey: "source_meteoswiss",
                   url: "https://opendatadocs.meteoswiss.ch/general/terms-of-use"),
        DataSource(name: "© Météo-France", detailKey: "source_meteofrance",
                   url: "https://www.etalab.gouv.fr/licence-ouverte-open-licence/"),
        DataSource(name: "© Český hydrometeorologický ústav (ČHMÚ)", detailKey: "source_chmi",
                   url: "https://www.chmi.cz/o-chmu/caste-dotazy-faq/open-data"),
        DataSource(name: "© IMGW-PIB", detailKey: "source_imgw",
                   url: "https://danepubliczne.imgw.pl/regulations"),
        DataSource(name: "© Royal Meteorological Institute of Belgium (RMI)", detailKey: "source_rmi",
                   url: "https://opendata.meteo.be/termsandconditions"),
        DataSource(name: "© Vlaamse Milieumaatschappij (VMM)", detailKey: "source_vmm",
                   url: "https://creativecommons.org/licenses/by/4.0/"),
        DataSource(name: "© Slovenský hydrometeorologický ústav (SHMÚ)", detailKey: "source_shmu",
                   url: "https://opendata.shmu.sk/README.txt"),
        DataSource(name: "© Lietuvos hidrometeorologijos tarnyba prie Aplinkos ministerijos (LHMT)", detailKey: "source_lhmt",
                   url: "https://api.meteo.lt/"),
        DataSource(name: "© Keskkonnaagentuur (Estonian Environment Agency)", detailKey: "source_kaur",
                   url: "https://keskkonnaportaal.ee/et/avaandmed/meteoroloogiliste-radarite-andmestik"),
        DataSource(name: "© Met Éireann", detailKey: "source_met_eireann",
                   url: "https://www.met.ie/about-us/specialised-services/open-data"),
        DataSource(name: "© Državni hidrometeorološki zavod (DHMZ)", detailKey: "source_dhmz",
                   url: "https://klima.hr/razno/katalog_i_cjenikDHMZ.pdf"),
        DataSource(name: "© Danish Meteorological Institute (DMI)", detailKey: "source_dmi",
                   url: "https://www.dmi.dk/friedata/dokumentation/terms-of-use"),
        DataSource(name: "© Koninklijk Nederlands Meteorologisch Instituut (KNMI)", detailKey: "source_knmi",
                   url: "https://creativecommons.org/licenses/by/4.0/"),
        DataSource(name: "© Finnish Meteorological Institute (FMI)", detailKey: "source_fmi",
                   url: "https://en.ilmatieteenlaitos.fi/open-data-licence"),
        DataSource(name: "© Swedish Meteorological and Hydrological Institute (SMHI)", detailKey: "source_smhi",
                   url: "https://www.smhi.se/data/om-smhis-data/villkor-for-anvandning"),
        DataSource(name: "© Norwegian Meteorological Institute (MET Norway)", detailKey: "source_met_norway",
                   url: "https://www.met.no/en/free-meteorological-data/Licensing-and-crediting"),
        DataSource(name: "© HungaroMet", detailKey: "source_hungaromet",
                   url: "https://creativecommons.org/licenses/by/4.0/"),
        DataSource(name: "© Icelandic Meteorological Office (Veðurstofa Íslands)", detailKey: "source_imo",
                   url: "https://en.vedur.is/about-imo/the-web/conditions"),
        DataSource(name: "© Malta MET Office, Malta International Airport", detailKey: "source_malta_met",
                   url: "https://creativecommons.org/licenses/by/4.0/"),
        DataSource(name: "© GeoSphere Austria, Meteopress", detailKey: "source_geosphere",
                   url: "https://data.hub.geosphere.at/en/dataset/radar_volumen_hochficht-v1-5min"),
        DataSource(name: "© Administrația Națională de Meteorologie (ANM)", detailKey: "source_anm",
                   url: "https://creativecommons.org/licenses/by/4.0/"),
        DataSource(name: "© Agencia Estatal de Meteorología (AEMET)", detailKey: "source_aemet",
                   url: "https://www.aemet.es/es/nota_legal"),
        // Public domain, so no ©. NOAA's terms ask that processed data not
        // pass for its own and that nothing suggest it endorses meteocool:
        // the details and the footer say both.
        DataSource(name: "NOAA National Weather Service (NWS)", detailKey: "source_noaa",
                   url: "https://www.weather.gov/disclaimer"),
        DataSource(name: "NOAA National Severe Storms Laboratory (NSSL) · MRMS", detailKey: "source_noaa_mrms",
                   url: "https://www.nssl.noaa.gov/projects/mrms/"),
        // MRMS takes in Canada's radars; NOAA's terms give the credit's
        // wording, so its sentence stays in English everywhere.
        DataSource(name: "Environment Canada", detailKey: "source_environment_canada",
                   url: "https://www.canada.ca/en/environment-climate-change.html"),
        // Every network above but Germany's, Austria's, the United States' and Canada's comes through it.
        DataSource(name: "EUMETNET Open Radar Data", detailKey: "source_eumetnet",
                   url: "https://eumetnet.github.io/openradardata-documentation/"),
        DataSource(name: "© EUMETNET", detailKey: "source_stations",
                   url: "https://creativecommons.org/licenses/by/4.0/"),
        DataSource(name: "LANUK NRW", detailKey: "source_lanuk",
                   url: "https://www.govdata.de/dl-de/zero-2-0"),
        DataSource(name: "© Blitzortung.org", detailKey: "source_blitzortung",
                   url: "https://www.blitzortung.org/en/contact.php"),
        DataSource(name: "EUMETSAT · KNMI", detailKey: "source_eumetsat",
                   url: "https://creativecommons.org/licenses/by/4.0/"),
        // The clouds over the United States; public domain, as NOAA's radars above.
        DataSource(name: "NOAA · GOES-19", detailKey: "source_noaa_goes",
                   url: "https://www.weather.gov/disclaimer"),
        DataSource(name: "© Open-Meteo.com", detailKey: "source_openmeteo",
                   url: "https://open-meteo.com/en/licence"),
        DataSource(name: "© OpenStreetMap contributors", detailKey: "source_osm",
                   url: "https://www.openstreetmap.org/copyright"),
        DataSource(name: "© Protomaps", detailKey: "source_protomaps",
                   url: "https://protomaps.com"),
        DataSource(name: "VersaTiles", detailKey: "source_versatiles",
                   url: "https://versatiles.org/sources/"),
        DataSource(name: "© Mapterhorn", detailKey: "source_mapterhorn",
                   url: "https://mapterhorn.com/attribution"),
        DataSource(name: "matplotlib", detailKey: "source_matplotlib",
                   url: "https://creativecommons.org/publicdomain/zero/1.0/"),
        DataSource(name: "Freepik", detailKey: "source_freepik",
                   url: "https://www.freepik.com"),
        DataSource(name: "Vitaly Gorbachev · Freepik", detailKey: "source_gorbachev",
                   url: "https://www.freepik.com/author/vitaly-gorbachev"),
        DataSource(name: "izcyk · Sketchfab", detailKey: "source_aircraft",
                   url: "https://sketchfab.com/3d-models/airbus-a320-lufthansa-with-cockpit-interior-3752efaa49d24f7096c0024dc8a9c26c"),
    ]
}

/// One piece of third-party software and the notice its licence asks to
/// reproduce. `Licences.json` lists them, generated by `scripts/licences.py`
/// from `licences/` (the app's own) and core's notices (the web map's).
struct Licence: Decodable {
    /// What it is, in English; looked up in the translations first.
    let name: String
    /// Its licences, such as `MIT` or `BSD-3-Clause`.
    let licence: String
    /// The copyright lines and licence texts, verbatim.
    let text: String

    static let all: [Licence] = {
        guard let url = Bundle.main.url(forResource: "Licences", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let licences = try? JSONDecoder().decode([Licence].self, from: data) else {
            assertionFailure("Licences.json missing or malformed")
            return []
        }
        return licences
    }()
}

/// Data Licences: who the map's data and artwork are from, each opening its
/// licence, and the open-source licences. The maps link it from their
/// bottom-right corner, as Apple's Maps links its own.
final class DataLicencesViewController: UITableViewController {
    /// The sheet the maps' link opens, with its Done button.
    static func sheet() -> UIViewController {
        let navigation = UINavigationController(rootViewController: DataLicencesViewController())
        navigation.modalPresentationStyle = .pageSheet
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        return navigation
    }

    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = NSLocalizedString("data_licences", comment: "licence")
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "source")
        tableView.accessibilityIdentifier = "dataLicences"
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? DataSource.all.count : 1
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? NSLocalizedString("data_sources_header", comment: "header") : nil
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 0 ? NSLocalizedString("data_sources_footer", comment: "footer") : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "source", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        if indexPath.section == 0 {
            let source = DataSource.all[indexPath.row]
            content.text = source.name
            content.secondaryText = NSLocalizedString(source.detailKey, comment: "data source")
            content.secondaryTextProperties.color = .secondaryLabel
            // Opens the licence in Safari.
            let arrow = UIImageView(image: UIImage(systemName: "arrow.up.forward"))
            arrow.tintColor = .tertiaryLabel
            arrow.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium)
            cell.accessoryView = arrow
            cell.accessoryType = .none
            cell.accessibilityTraits = .link
        } else {
            content = UIListContentConfiguration.cell()
            content.text = NSLocalizedString("open_source_header", comment: "licence")
            cell.accessoryView = nil
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityTraits = .button
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 {
            if let url = URL(string: DataSource.all[indexPath.row].url) { UIApplication.shared.open(url) }
        } else {
            navigationController?.pushViewController(LicencesViewController(), animated: true)
        }
    }
}

/// The open-source licences, under Data Licences. A tap shows one in full.
final class LicencesViewController: UITableViewController {
    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = NSLocalizedString("open_source_header", comment: "licence")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "licence")
        tableView.accessibilityIdentifier = "licences"
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        Licence.all.count
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        NSLocalizedString("open_source_footer", comment: "licence")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "licence", for: indexPath)
        let licence = Licence.all[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = NSLocalizedString(licence.name, comment: "licence")
        content.secondaryText = licence.licence
        content.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        navigationController?.pushViewController(LicenceViewController(licence: Licence.all[indexPath.row]), animated: true)
    }
}

/// Shows one `Licence` in full, selectable so it can be copied.
final class LicenceViewController: UIViewController {
    private let licence: Licence

    init(licence: Licence) {
        self.licence = licence
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = NSLocalizedString(licence.name, comment: "licence")
        view.backgroundColor = .systemBackground
        let text = UITextView()
        text.isEditable = false
        text.text = licence.text
        // Licence texts are laid out for a fixed-width font: lists, indents.
        text.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 12, weight: .regular))
        text.adjustsFontForContentSizeCategory = true
        text.textColor = .label
        text.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        text.accessibilityIdentifier = "licence.text"
        text.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(text)
        NSLayoutConstraint.activate([
            text.topAnchor.constraint(equalTo: view.topAnchor),
            text.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            text.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            text.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
        ])
    }
}
