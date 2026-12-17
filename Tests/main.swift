import Contacts
import Foundation

var passed = 0
var failed = 0
let language = CommandLine.arguments.last

func check(_ condition: Bool, _ name: String) {
    if condition { passed += 1 } else { failed += 1; print("FAIL:", name) }
}

func contact(_ name: String) -> Contact {
    let person = CNMutableContact()
    person.givenName = name
    return Contact(person)
}

check(ContactsViewModel().results.isEmpty, "пустая адресная книга")
let empty = contact("")
check(empty.name == (language == "en" ? "No Name" : "Без имени"), "контакт без имени")
check(empty.phones.isEmpty && empty.emails.isEmpty, "нет телефона и почты")

let company = CNMutableContact()
company.organizationName = "ИТМО"
check(Contact(company).name == "ИТМО", "организация вместо имени")

let model = ContactsViewModel(contacts: [contact("Игорь"), contact("Анна"), contact("Антон")])
check(model.results.map(\.name) == ["Анна", "Антон", "Игорь"], "по возрастанию")
model.ascending = false
check(model.results.map(\.name) == ["Игорь", "Антон", "Анна"], "по убыванию")
model.search = "  АН  "
check(model.results.map(\.name) == ["Антон", "Анна"], "поиск без учёта регистра и пробелов")
model.search = "нн"
check(model.results.map(\.name) == ["Анна"], "поиск по части имени")
model.search = "Пётр"
check(model.results.isEmpty, "нет совпадений")
model.search = ""
check(model.results.map(\.name) == ["Игорь", "Антон", "Анна"], "сброс поиска сохраняет сортировку")

print("\(language ?? ""): пройдено \(passed), ошибок: \(failed)")
if failed > 0 { exit(1) }
